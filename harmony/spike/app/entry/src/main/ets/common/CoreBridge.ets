// Shared spike helpers: network facts from the OS, core calls, and a status file
// that the VPN extension writes and the UI reads (they run in different processes).
import { connection } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import bridge from 'libxdialbridge.so';

export const DIRECT_PROFILE: string =
  '{"lines":[{"id":"direct","type":"direct","enabled":true}],"rule_sets":[],' +
  '"scenarios":[{"id":"s","default_line_id":"direct","bindings":[]}],"active_scenario_id":"s"}';

// Exercises DNS + HTTPS through the core's protected resource path.
export const REMOTE_PROFILE: string =
  '{"lines":[{"id":"direct","type":"direct","enabled":true}],"rule_sets":[{"id":"apple","type":"url","enabled":true,' +
  '"url":"https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo/geosite/apple.json","format":"source"}],' +
  '"scenarios":[{"id":"s","default_line_id":"direct","bindings":[{"rule_set_id":"apple","line_id":"direct"}]}],' +
  '"active_scenario_id":"s"}';

// The system CA directory documented for HarmonyOS native networking.
export const SYSTEM_CERT_DIR: string = '/etc/security/certificates';

export class NetworkFacts {
  ifname: string = '';
  index: number = 0;
  type: string = 'other';
  mtu: number = 1500;
  addresses: string[] = [];
  dns: string[] = [];
  error: string = '';
}

class FactsJson {
  mtu: number = 1500;
  flags: number = 17;
  addresses: string[] = [];
}

class InterfaceJson {
  name: string = '';
  index: number = 0;
  type: string = '';
  facts: FactsJson = new FactsJson();
}

export class CoreResult {
  ok: boolean = false;
  value: string = '';
  message: string = '';
}

export function parseResult(raw: string): CoreResult {
  try {
    return JSON.parse(raw) as CoreResult;
  } catch (e) {
    const r = new CoreResult();
    r.message = raw;
    return r;
  }
}

export async function call(op: string, a: string = '', b: string = '', c: string = '', n: number = 0): Promise<string> {
  return bridge.call(op, a, b, c, n);
}

export function collectNetwork(): NetworkFacts {
  const facts = new NetworkFacts();
  try {
    const net = connection.getDefaultNetSync();
    if (net.netId === 0) {
      facts.error = 'no default network';
      return facts;
    }
    const props = connection.getConnectionPropertiesSync(net);
    const caps = connection.getNetCapabilitiesSync(net);
    facts.ifname = props.interfaceName;
    facts.mtu = props.mtu > 0 ? props.mtu : 1500;
    facts.addresses = props.linkAddresses.map((l) => `${l.address.address.split('%')[0]}/${l.prefixLength}`);
    // HarmonyOS may report placeholder entries such as "*"; keep IP literals only.
    facts.dns = props.dnses.map((d) => d.address.split('%')[0])
      .filter((a: string) => /^[0-9.]+$/.test(a) || (a.includes(':') && /^[0-9a-fA-F:.]+$/.test(a)));
    if (caps.bearerTypes.indexOf(connection.NetBearType.BEARER_WIFI) >= 0) {
      facts.type = 'wifi';
    } else if (caps.bearerTypes.indexOf(connection.NetBearType.BEARER_CELLULAR) >= 0) {
      facts.type = 'cellular';
    }
  } catch (e) {
    facts.error = JSON.stringify(e);
  }
  return facts;
}

export function interfacesJson(f: NetworkFacts): string {
  const item = new InterfaceJson();
  item.name = f.ifname;
  item.index = f.index;
  item.type = f.type;
  item.facts.mtu = f.mtu;
  item.facts.addresses = f.addresses;
  return JSON.stringify([item]);
}

class ProbeIndex {
  if_nametoindex: number = 0;
  sysfs_ifindex: number = 0;
}

class GoInterface {
  name: string = '';
  index: number = 0;
}

class GoInterfaces {
  ok: boolean = false;
  value: GoInterface[] = [];
}

// Load the core in this process, wire OS facts, and compile a configuration.
export async function prepareCore(profile: string, stateDir: string, log: (line: string) => void): Promise<CoreResult> {
  const facts = collectNetwork();
  log(`network: ${JSON.stringify(facts)}`);
  const probe = await call('probe', facts.ifname);
  log(`probe: ${probe}`);
  try {
    const p = JSON.parse(probe) as ProbeIndex;
    facts.index = p.if_nametoindex > 0 ? p.if_nametoindex : p.sysfs_ifindex;
  } catch (e) {
    facts.index = 0;
  }
  log(`load: ${await call('load')}`);
  const goIfs = await call('interfaces');
  log(`go interfaces: ${goIfs}`);
  if (facts.index <= 0) {
    try {
      const found = (JSON.parse(goIfs) as GoInterfaces).value.find((i: GoInterface) => i.name === facts.ifname);
      facts.index = found !== undefined ? found.index : 0;
    } catch (e) {
      facts.index = 0;
    }
  }
  log(`interface index: ${facts.index}`);
  if (facts.index <= 0) {
    facts.index = 1; // Placeholder; the index source failures are in the log above.
  }
  log(`setenv: ${await call('setenv', 'SSL_CERT_DIR', SYSTEM_CERT_DIR)}`);
  const created = parseResult(await call('create'));
  if (!created.ok) return created;
  log(`set_network: ${await call('set_network', interfacesJson(facts), facts.ifname, '', facts.index)}`);
  try {
    if (!fileIo.accessSync(stateDir)) {
      fileIo.mkdirSync(stateDir, true);
    }
  } catch (e) {
    log(`mkdir ${stateDir} failed: ${JSON.stringify(e)}`);
  }
  const raw = await call('prepare', profile, JSON.stringify(facts.dns), stateDir);
  const result = parseResult(raw);
  log(`prepare: ok=${result.ok} len=${result.value.length} ${result.ok ? '' : raw}`);
  return result;
}

export function statusPath(filesDir: string): string {
  return `${filesDir}/vpn-status.log`;
}

export function appendStatus(filesDir: string, line: string): void {
  const stamp = new Date().toISOString().substring(11, 19);
  const file = fileIo.openSync(statusPath(filesDir), fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.APPEND);
  fileIo.writeSync(file.fd, `${stamp} ${line}\n`);
  fileIo.closeSync(file);
}

export function readStatus(filesDir: string): string {
  try {
    return fileIo.readTextSync(statusPath(filesDir));
  } catch (e) {
    return '(no VPN status yet)';
  }
}

export function clearStatus(filesDir: string): void {
  try {
    fileIo.unlinkSync(statusPath(filesDir));
  } catch (e) {
    // Nothing to clear.
  }
}
