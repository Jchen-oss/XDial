// VPN extension: owns the TUN and the Go core for one session. Writes progress to
// a status file the UI reads. The extension serializes network and user changes.
import { VpnExtensionAbility, vpnExtension, connection } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { rpc } from '@kit.IPCKit';
import { appendStatus, call, prepareCore, collectNetwork, interfacesJson, parseResult } from '../common/CoreBridge';
import { BIND_ONLY_PARAM } from '../common/ExtensionBinding';

import { fileIo } from '@kit.CoreFileKit';
import { atomicWrite, readProfile, profileAction, ProfileView, RoutingChoice } from '../common/ProfileStore';
import { acknowledge, endRequest, publishScenario, requested, TrafficSample, trafficPath, vpnWant } from '../common/VpnRecovery';
import { noticeDisconnect, noticeReconnected, noticeScenario } from '../common/Notices';
import { NETWORK_RECONNECT, readFlag } from '../common/Prefs';
import { clearProbeFiles, ConnectionEventKind, EgressProbeResult, probeResultPath, readProbeRequest,
  recordConnection, TimelineWriter } from '../common/ConnectionDiagnostics';

const TUN_ADDRESS: string = '198.18.0.1';
const TUN_PREFIX: number = 15;
const TUN_DNS: string = '198.18.0.2';
const TUN_MTU: number = 1500;

class TrafficTotals { upload_bytes: number = 0; download_bytes: number = 0; }

// The scenario's display name for notices; falls back to its id.
function scenarioLabel(profile: string): string {
  try {
    const view = JSON.parse(profile) as ProfileView;
    const item = view.scenarios.find((s: RoutingChoice) => s.id === view.active_scenario_id);
    return item?.name || view.active_scenario_id;
  } catch (e) {
    return '';
  }
}

export default class XDialVpnAbility extends VpnExtensionAbility {
  private vpn: vpnExtension.VpnConnection | undefined = undefined;
  private timers: number[] = [];

  private token: string = '';
  private closed: boolean = false;
  private refreshTimer: number = -1;
  private tunFd: number = -1;
  private underlayLost: boolean = false;
  private selectionCommitted: boolean = false;
  private switchedScenario: string = '';

  private probeBusy: boolean = false;
  private completedProbe: string = '';
  private probeEpoch: number = 0;

  // Set when a bind cold-starts this extension; such an instance owns no session.
  private bindOnly: boolean = false;
  private bindStub: rpc.RemoteObject | undefined = undefined;

  // The host binds the running extension (ExtensionBinding) so the system counts an
  // app process as connected to it and lifts it out of the first low-memory-kill tier.
  // The object carries no calls, but the framework ends the extension without one.
  onConnect(_want: Want): rpc.RemoteObject {
    if (this.bindStub === undefined) {
      this.bindStub = new rpc.RemoteObject('com.xd.xdial.vpn.bind');
    }
    return this.bindStub;
  }

  private record(kind: ConnectionEventKind): void {
    recordConnection(this.context.filesDir, TimelineWriter.Tunnel, kind);
  }

  private invalidateEgress(dir: string): void {
    this.probeEpoch++;
    clearProbeFiles(dir, this.token);
  }

  private async publishEgress(dir: string, profile: string): Promise<void> {
    if (this.probeBusy || this.closed || requested(dir) !== this.token) return;
    const id = readProbeRequest(dir, this.token);
    if (!id || this.completedProbe === id) return;
    const epoch = this.probeEpoch;
    this.probeBusy = true;
    try {
      const scenario = (JSON.parse(profile) as ProfileView).active_scenario_id;
      const reply = parseResult(await call('egress_probe', profile));
      const snapshot = reply.ok ? JSON.parse(reply.value) as EgressProbeResult : new EgressProbeResult();
      if (this.closed || epoch !== this.probeEpoch || requested(dir) !== this.token || readProbeRequest(dir, this.token) !== id) return;
      snapshot.id = id;
      snapshot.scenario = scenario;
      snapshot.at = Date.now();
      snapshot.unavailable = !reply.ok;
      atomicWrite(probeResultPath(dir, this.token), JSON.stringify(snapshot));
      this.completedProbe = id;
      this.record(ConnectionEventKind.Probe);
    } catch (e) {
      this.completedProbe = id;
    } finally {
      this.probeBusy = false;
    }
  }

  // The UI runs in another process and cannot reach this core, so publish totals.
  private async publishTraffic(dir: string): Promise<void> {
    try {
      const raw = await call('traffic');
      if (!raw || this.closed || requested(dir) !== this.token) return;
      const totals = JSON.parse(raw) as TrafficTotals;
      if (typeof totals.upload_bytes !== 'number' || typeof totals.download_bytes !== 'number') return;
      const sample: TrafficSample = { up: totals.upload_bytes, down: totals.download_bytes, at: Date.now() };
      atomicWrite(trafficPath(dir, this.token), JSON.stringify(sample));
    } catch (e) {
      // Speed display is best effort; the session must not depend on it.
    }
  }

  // Ends this session from inside the extension, e.g. when reconnect is turned off.
  private async endSession(reason: string): Promise<void> {
    const dir = this.context.filesDir;
    this.log(reason);
    this.record(ConnectionEventKind.Disconnected);
    this.closed = true;
    endRequest(dir, this.token);
    await noticeDisconnect(dir, false);
    vpnExtension.stopVpnExtensionAbility(vpnWant(this.context.applicationInfo.name, this.token))
      .catch((e: Error) => this.log('stop failed: ' + e.message));
  }

  private watchSession(profile: string, last: string): void {
    if (this.closed) return;
    this.refreshTimer = setTimeout(async () => {
      try {
        const facts = collectNetwork();
        const key = JSON.stringify([facts.ifname, facts.dns.join(',')]);
        const dir = this.context.filesDir;
        await this.publishTraffic(dir);
        const candidate = 'candidate-' + this.token;
        const switching = fileIo.accessSync(dir + '/' + candidate);
        if (this.selectionCommitted) {
          this.persistSelection(dir, candidate);
          return;
        }
        if (this.closed || requested(dir) !== this.token) return;
        if (!facts.ifname || !facts.dns.length || facts.dns.includes(TUN_DNS)) {
          if (!this.underlayLost) {
            this.invalidateEgress(dir);
            this.record(ConnectionEventKind.UnderlayLost);
            if (!readFlag(dir, NETWORK_RECONNECT, true)) {
              await this.endSession('underlay unavailable, network reconnect off');
              return;
            }
            this.underlayLost = true;
            this.log('underlay unavailable');
            await call('stop');
            await noticeDisconnect(dir, true);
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
            this.record(ConnectionEventKind.UnderlayRestored);
            this.log('session restored after underlay loss');
            await noticeReconnected(dir, scenarioLabel(profile));
          } finally {
            if (this.underlayLost) await call('stop');
          }
          return;
        }
        if (!switching && key === last) {
          // Probes use the live configuration without delaying network monitoring.
          this.publishEgress(dir, profile);
          return;
        }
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
          this.invalidateEgress(dir);
          if (!switching) this.record(ConnectionEventKind.NetworkChanged);
          if (switching) publishScenario(dir, this.token, (JSON.parse(next) as ProfileView).active_scenario_id);
          profile = next;
          last = key;
          if (switching && !this.closed && requested(dir) === this.token) {
            this.switchedScenario = scenarioLabel(next);
            this.selectionCommitted = true;
            this.persistSelection(dir, candidate);
          }
        } catch (e) {
          if (switching) {
            this.record(ConnectionEventKind.SceneSwitchFailed);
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
    this.record(ConnectionEventKind.SceneChanged);
    this.log('场景切换成功');
    noticeScenario(dir, this.switchedScenario);
  }

  private log(line: string): void {
    appendStatus(this.context.filesDir, `[vpn] ${line}`);
  }

  onCreate(want: Want): void {
    // A bind launches a stopped extension. Build no tunnel; end it at once.
    if (want.parameters?.[BIND_ONLY_PARAM] === true) {
      this.bindOnly = true;
      this.closed = true;
      vpnExtension.stopVpnExtensionAbility(want).catch((e: Error) => this.log('bind-only stop failed: ' + e.message));
      return;
    }
    this.token = String(want.parameters?.['request'] ?? '');
    if (!this.token || requested(this.context.filesDir) !== this.token) {
      vpnExtension.stopVpnExtensionAbility(want).catch((e: Error) => this.log(e.message));
      return;
    }
    this.invalidateEgress(this.context.filesDir);
    this.record(ConnectionEventKind.Prepare);
    this.startSelected().catch((e: Error) => {
      this.log(`connect failed: ${JSON.stringify(e)} ${e?.message ?? ''}`);
      if (!this.closed) {
        if (requested(this.context.filesDir) === this.token) this.record(ConnectionEventKind.ConnectFailed);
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
    if (this.closed || requested(this.context.filesDir) !== this.token) throw new Error('connection cancelled');
    this.record(ConnectionEventKind.TunnelCreated);
    this.log(`vpn.create fd=${fd}`);
    await call('route_probe', '', '', '', fd);
    const dns = JSON.stringify(collectNetwork().dns);
    const started = parseResult(await call('start', profile, config, dns, fd));
    if (!started.ok) throw new Error(started.message);
    if (this.closed || requested(this.context.filesDir) !== this.token) throw new Error('connection cancelled');
    publishScenario(this.context.filesDir, this.token, (JSON.parse(profile) as ProfileView).active_scenario_id);
    acknowledge(this.context.filesDir, this.token);
    this.record(ConnectionEventKind.Connected);
    this.log('VPN session started');
    // Follows a restart after process loss; a fresh connect has nothing pending.
    await noticeReconnected(this.context.filesDir, scenarioLabel(profile));
    this.watchSession(profile, JSON.stringify([initial.ifname, initial.dns.join(',')]));
    for (const delay of [3000, 10000, 30000, 60000]) {
      this.timers.push(setTimeout(() => {
        call('diag').then((d: string) => this.log(`diag+${delay / 1000}s: ${d}`));
      }, delay));
    }
  }

  onDestroy(): void {
    this.bindStub = undefined;
    // A bind-only instance never started a core or a tunnel.
    if (this.bindOnly) return;
    this.closed = true;
    endRequest(this.context.filesDir, this.token);
    clearTimeout(this.refreshTimer);
    this.log('onDestroy');
    this.timers.forEach((t: number) => clearTimeout(t));
    call('stop').then((r: string) => this.log(`stop: ${r}`));
    this.vpn?.destroy().then(() => this.log('vpn destroyed')).catch((e: Error) => this.log(`destroy failed ${JSON.stringify(e)}`));
  }
}
