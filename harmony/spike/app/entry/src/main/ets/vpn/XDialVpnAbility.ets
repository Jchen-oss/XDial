// VPN extension: owns the TUN and the Go core for one session. Writes progress to
// a status file the UI reads. Spike only: Direct-only or one remote rule set.
import { VpnExtensionAbility, vpnExtension, connection } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { appendStatus, call, DIRECT_PROFILE, prepareCore, REMOTE_PROFILE, collectNetwork, interfacesJson, parseResult } from '../common/CoreBridge';

import { acknowledge, endRequest, requested } from '../common/VpnRecovery';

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

  private watchDns(profile: string, last: string): void {
    if (this.closed) return;
    this.refreshTimer = setTimeout(async () => {
      try {
        const facts = collectNetwork();
        const key = JSON.stringify([facts.ifname, facts.dns.join(',')]);
        if (facts.ifname && facts.dns.length && !facts.dns.includes(TUN_DNS) && key !== last) {
          facts.index = Number(await call('ifindex', facts.ifname));
          if (facts.index > 0 && !this.closed) {
            const snapshot = JSON.stringify({ DNS: facts.dns, Interfaces: interfacesJson(facts), Name: facts.ifname, Index: facts.index });
            const r = await call('refresh_dns', profile, snapshot, this.context.filesDir + '/state');
            if (parseResult(r).ok) last = key;
          }
        }
      } finally {
        this.watchDns(profile, last);
      }
    }, 1000);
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
    const mode = want.parameters !== undefined ? String(want.parameters['profile'] ?? 'direct') : 'direct';
    this.log(`onCreate profile=${mode}`);
    this.connect(mode === 'remote' ? REMOTE_PROFILE : DIRECT_PROFILE).catch((e: Error) => {
      this.log(`connect failed: ${JSON.stringify(e)} ${e?.message ?? ''}`);
      if (!this.closed) {
        vpnExtension.stopVpnExtensionAbility(want).catch((err: Error) => this.log('stop failed: ' + err.message));
      }
    });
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
    this.log(`vpn.create fd=${fd}`);
    await call('route_probe', '', '', '', fd);
    const dns = JSON.stringify(collectNetwork().dns);
    const started = parseResult(await call('start', profile, config, dns, fd));
    if (!started.ok) throw new Error(started.message);
    if (this.closed || requested(this.context.filesDir) !== this.token) throw new Error('connection cancelled');
    acknowledge(this.context.filesDir, this.token);
    this.log('VPN session started');
    this.watchDns(profile, JSON.stringify([initial.ifname, initial.dns.join(',')]));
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
