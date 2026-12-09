// VPN extension: owns the TUN and the Go core for one session. Writes progress to
// a status file the UI reads. The extension serializes network and user changes.
import { VpnExtensionAbility, vpnExtension, connection } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { appendStatus, call, prepareCore, collectNetwork, interfacesJson, parseResult } from '../common/CoreBridge';

import { fileIo } from '@kit.CoreFileKit';
import { readProfile, profileAction, ProfileView } from '../common/ProfileStore';
import { acknowledge, endRequest, publishScenario, requested } from '../common/VpnRecovery';

const TUN_ADDRESS: string = '198.18.0.1';
const TUN_PREFIX: number = 15;
const TUN_DNS: string = '198.18.0.2';
const TUN_MTU: number = 1500;

export default class XDialVpnAbility extends VpnExtensionAbility {
  private vpn: vpnExtension.VpnConnection | undefined = undefined;
  private timers: number[] = [];

  private token: string = '';
  private closed: boolean = false;
  private refreshTimer: number = -1;
  private tunFd: number = -1;
  private underlayLost: boolean = false;
  private selectionCommitted: boolean = false;

  private watchSession(profile: string, last: string): void {
    if (this.closed) return;
    this.refreshTimer = setTimeout(async () => {
      try {
        const facts = collectNetwork();
        const key = JSON.stringify([facts.ifname, facts.dns.join(',')]);
        const dir = this.context.filesDir;
        const candidate = 'candidate-' + this.token;
        const switching = fileIo.accessSync(dir + '/' + candidate);
        if (this.selectionCommitted) {
          this.persistSelection(dir, candidate);
          return;
        }
        if (this.closed || requested(dir) !== this.token) return;
        if (!facts.ifname || !facts.dns.length || facts.dns.includes(TUN_DNS)) {
          if (!this.underlayLost) {
            this.underlayLost = true;
            this.log('underlay unavailable');
            await call('stop');
          }
          return;
        }
        if (this.underlayLost) {
          try {
            const ready = await prepareCore(profile, dir + '/state', () => {});
            if (!ready.ok || this.closed || requested(dir) !== this.token) return;
            const started = parseResult(await call('start', profile, ready.value, JSON.stringify(facts.dns), this.tunFd));
            if (!started.ok) return;
            this.underlayLost = false;
            last = key;
            this.log('session restored after underlay loss');
          } finally {
            if (this.underlayLost) await call('stop');
          }
          return;
        }
        if (!switching && key === last) return;
        try {
          facts.index = Number(await call('ifindex', facts.ifname));
          if (facts.index <= 0) throw new Error('底层接口不可用');
          const next = switching ? await readProfile(dir, candidate) : profile;
          if (this.closed || requested(dir) !== this.token) return;
          const snapshot = JSON.stringify({ DNS: facts.dns, Interfaces: interfacesJson(facts), Name: facts.ifname, Index: facts.index });
          const ready = parseResult(await call('prepare_switch', next, snapshot, dir + '/state'));
          if (!ready.ok) throw new Error('候选配置准备失败');
          if (this.closed || requested(dir) !== this.token) {
            await call('finish_switch', 'abort');
            return;
          }
          const committed = parseResult(await call('finish_switch', 'commit'));
          if (!committed.ok) throw new Error('候选配置提交失败');
          if (switching) publishScenario(dir, this.token, (JSON.parse(next) as ProfileView).active_scenario_id);
          profile = next;
          last = key;
          if (switching && !this.closed && requested(dir) === this.token) {
            this.selectionCommitted = true;
            this.persistSelection(dir, candidate);
          }
        } catch (e) {
          if (switching) {
            this.log('场景切换失败：' + (e as Error).message);
            if (fileIo.accessSync(dir + '/' + candidate)) fileIo.unlinkSync(dir + '/' + candidate);
          }
        }
      } finally {
        this.watchSession(profile, last);
      }
    }, 1000);
  }

  private persistSelection(dir: string, candidate: string): void {
    try {
      fileIo.renameSync(dir + '/' + candidate, dir + '/profile.sealed');
    } catch (e) {
      // Keep the encrypted candidate and retry without committing the engine twice.
      return;
    }
    this.selectionCommitted = false;
    this.log('场景切换成功');
  }

  private log(line: string): void {
    appendStatus(this.context.filesDir, `[vpn] ${line}`);
  }

  onCreate(want: Want): void {
    this.token = String(want.parameters?.['request'] ?? '');
    if (!this.token || requested(this.context.filesDir) !== this.token) {
      vpnExtension.stopVpnExtensionAbility(want).catch((e: Error) => this.log(e.message));
      return;
    }
    this.startSelected().catch((e: Error) => {
      this.log(`connect failed: ${JSON.stringify(e)} ${e?.message ?? ''}`);
      if (!this.closed) {
        vpnExtension.stopVpnExtensionAbility(want).catch((err: Error) => this.log('stop failed: ' + err.message));
      }
    });
  }

  private async startSelected(): Promise<void> {
    const raw = await readProfile(this.context.filesDir);
    const view = JSON.parse(raw) as ProfileView;
    await this.connect(await profileAction('select', raw, view.active_scenario_id));
  }

  private async connect(profile: string): Promise<void> {
    const vpn = vpnExtension.createVpnConnection(this.context);
    this.vpn = vpn;
    let processProtected = false;
    try {
      await vpn.protectProcessNet();
      processProtected = true;
      this.log('protectProcessNet: ok');
    } catch (e) {
      this.log(`protectProcessNet: failed ${JSON.stringify(e)}`);
    }

    const initial = collectNetwork();
    const prepared = await prepareCore(profile, `${this.context.filesDir}/state`, (l: string) => this.log(l));
    if (!prepared.ok) {
      throw new Error(prepared.message);
    }
    const config = prepared.value;
    const v4 = (address: string): connection.NetAddress => ({ address: address, family: 1 } as connection.NetAddress);
    const vpnConfig: vpnExtension.VpnConfig = {
      addresses: [{ address: v4(TUN_ADDRESS), prefixLength: TUN_PREFIX } as connection.LinkAddress],
      routes: [{
        interface: '',
        destination: { address: v4('0.0.0.0'), prefixLength: 0 } as connection.LinkAddress,
        gateway: v4('0.0.0.0'),
        hasGateway: false,
        isDefaultRoute: true
      } as connection.RouteInfo],
      dnsAddresses: [TUN_DNS],
      mtu: TUN_MTU,
      isIPv4Accepted: true,
      isIPv6Accepted: false
    };
    if (!processProtected) {
      // Fallback: keep this app's own sockets out of the TUN.
      vpnConfig.blockedApplications = [this.context.applicationInfo.name];
    }
    if (this.closed || requested(this.context.filesDir) !== this.token) throw new Error('connection cancelled');
    const fd = await vpn.create(vpnConfig);
    this.tunFd = fd;
    this.log(`vpn.create fd=${fd}`);
    await call('route_probe', '', '', '', fd);
    const dns = JSON.stringify(collectNetwork().dns);
    const started = parseResult(await call('start', profile, config, dns, fd));
    if (!started.ok) throw new Error(started.message);
    if (this.closed || requested(this.context.filesDir) !== this.token) throw new Error('connection cancelled');
    publishScenario(this.context.filesDir, this.token, (JSON.parse(profile) as ProfileView).active_scenario_id);
    acknowledge(this.context.filesDir, this.token);
    this.log('VPN session started');
    this.watchSession(profile, JSON.stringify([initial.ifname, initial.dns.join(',')]));
    for (const delay of [3000, 10000, 30000, 60000]) {
      this.timers.push(setTimeout(() => {
        call('diag').then((d: string) => this.log(`diag+${delay / 1000}s: ${d}`));
      }, delay));
    }
  }

  onDestroy(): void {
    this.closed = true;
    endRequest(this.context.filesDir, this.token);
    clearTimeout(this.refreshTimer);
    this.log('onDestroy');
    this.timers.forEach((t: number) => clearTimeout(t));
    call('stop').then((r: string) => this.log(`stop: ${r}`));
    this.vpn?.destroy().then(() => this.log('vpn destroyed')).catch((e: Error) => this.log(`destroy failed ${JSON.stringify(e)}`));
  }
}
