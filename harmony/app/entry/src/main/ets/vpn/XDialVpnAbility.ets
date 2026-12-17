import { notify } from '../Notices';
import { Preference, readFlag } from '../DisplaySettings';
import { systemDateTime } from '@kit.BasicServicesKit';
import { ScenarioSession } from './ScenarioSession';
import { Scenarios, Intent, QUERY, REPLY, Request, Snapshot } from '../Session';
import { SessionChannel } from '../SessionChannel';
import { VpnExtensionAbility, vpnExtension, connection } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { loadSessionProfile } from '../Profile';
import { hilog } from '@kit.PerformanceAnalysisKit';
import bridge from 'libxdialbridge.so';
import { Network, NetworkEvents, refresh } from '../Network';
import { record } from './RecoveryLog';

interface Traffic {
  upload_bytes: number;
  download_bytes: number;
}

interface Lease {
  epoch: number;
  phase: string;
}

interface Recovery {
  state: Lease;
  scenarios: Scenarios;
  delay: number;
}

class Preparation {
  profile: string = '';
  selection: number = 0;
  stopOnNetworkChange: boolean = false;
  dns: string[] = [];
  netId: number = 0;
  mtu: number = 1500;
  base: string = '';
}

function link(address: string, family: number, prefixLength: number): connection.LinkAddress {
  return { address: { address, family }, prefixLength } as connection.LinkAddress;
}

function route(address: string, family: number): connection.RouteInfo {
  return {
    interface: '', destination: link(address, family, 0),
    gateway: { address, family }, hasGateway: false, isDefaultRoute: true
  } as connection.RouteInfo;
}

export default class XDialVpnAbility extends VpnExtensionAbility {
  private vpn?: vpnExtension.VpnConnection;
  private handle: number = 0;
  private closed: boolean = false;

  private events: NetworkEvents = new NetworkEvents();
  private timer: number = -1;
  private tick: number = -1;
  private generation: number = 0;
  private last: string = '';
  private want?: Want;

  private session: string = '';
  private intent?: Intent;
  private bus?: SessionChannel;
  private lease: Lease = { phase: 'connecting', epoch: 0 };
  private network: string = '';
  private scenes: ScenarioSession = new ScenarioSession();
  private interrupted: boolean = false;
  private connectedAt: number = -1;

  onCreate(want: Want): void {
    if (this.want || this.closed) return;
    this.want = want;
    this.open(want).catch(() => this.fail());
  }

  private async open(want: Want): Promise<void> {
    this.intent = new Intent(this.context.filesDir);
    const id = String(want.parameters?.['generation'] ?? '');
    if (!id || !want.parameters?.['request'] || id !== this.intent.current()) {
      throw new Error('invalid session');
    }
    this.session = id;
    this.bus = new SessionChannel(this.context.applicationInfo.name);
    await this.bus.listen(QUERY, raw => this.answer(raw));
    if (this.closed) return;
    this.changed();
    await this.connect();
  }

  private changed(): void {
    const notice: Request = { generation: this.session, request: '' };
    this.bus?.send(REPLY, JSON.stringify(notice));
  }

  private answer(raw: string): void {
    if (this.closed) return;
    try {
      const cmd = JSON.parse(raw) as Request;
      if (cmd.generation !== this.session || !cmd.request) return;
      if (cmd.selection !== undefined && this.lease.phase === 'connected' && cmd.epoch === this.lease.epoch) {
        this.reconcile('selection');
        if (this.closed || this.lease.phase !== 'connected' || cmd.epoch !== this.lease.epoch) return;
        const before = this.scenes.view.selected;
        this.scenes.select(cmd, this.handle, this.context.filesDir,
          () => !this.closed && this.intent?.current() === this.session, () => this.changed());
        if (this.scenes.view.selected !== before) {
          notify(this.context.filesDir, Preference.SceneNotice, '场景已切换');
        }
      }
      const traffic: Traffic = this.handle ? JSON.parse(bridge.traffic(this.handle)) as Traffic :
        { upload_bytes: 0, download_bytes: 0 };
      const reply: Snapshot = { generation: this.session, request: cmd.request,
        scenarios: this.scenes.view, ticket: this.scenes.ticket, notice: this.scenes.status(),
        phase: this.lease.phase, epoch: this.lease.epoch, network: this.network,
        sampledAt: systemDateTime.getUptime(systemDateTime.TimeType.STARTUP), connectedAt: this.connectedAt,
        upload: traffic.upload_bytes, download: traffic.download_bytes };
      if (this.lease.phase === 'connected' && this.handle) {
        try {
          reply.egress = bridge.egress(this.handle, cmd.probe === true && cmd.ticket === this.scenes.ticket &&
            cmd.epoch === this.lease.epoch && !!cmd.ticket);
        } catch {
          reply.egress = 'failed';
        }
      }
      this.bus?.send(REPLY, JSON.stringify(reply));
    } catch {
      hilog.warn(0, 'XDialVPN', 'snapshot unavailable');
    }
  }

  private async fail(): Promise<void> {
    if (this.closed) return;
    record(this.context.filesDir, 'failed');
    await this.close().catch(() => hilog.error(0, 'XDialVPN', 'release failed'));
    try {
      if (this.want && (!this.session || this.intent?.current() === this.session)) {
        await vpnExtension.stopVpnExtensionAbility(this.want);
      }
    } catch {
      hilog.error(0, 'XDialVPN', 'extension stop failed');
    }
  }

  private sample(): Network {
    try {
      return refresh(this.handle);
    } catch {
      // A disappearing interface can invalidate a snapshot between SDK calls.
      bridge.network(this.handle, '');
      return new Network();
    }
  }

  private reconcile(event: string): void {
    if (this.closed) return;
    const generation = ++this.generation;
    clearTimeout(this.timer);
    try {
      const net = this.sample();
      const result = JSON.parse(bridge.recover(this.handle)) as Recovery;
      const state = result.state.phase + ' #' + result.state.epoch + ' ' + net.type;
      if (this.connectedAt >= 0 && this.lease.phase !== result.state.phase) {
        if (result.state.phase === 'connected' && this.interrupted) {
          this.interrupted = false;
          notify(this.context.filesDir, Preference.DropNotice, 'VPN 已重新连接');
        } else if (!this.interrupted && ['waiting_network', 'backoff'].includes(result.state.phase)) {
          this.interrupted = true;
          notify(this.context.filesDir, Preference.DropNotice, 'VPN 连接中断，正在等待恢复');
        }
      }
      this.lease = result.state;
      this.scenes.view = result.scenarios;
      this.network = net.index > 0 ? net.type : '';
      if (this.connectedAt < 0 && result.state.phase === 'connected') {
        this.intent?.confirm(this.session);
        this.connectedAt = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
      }
      if (state !== this.last) this.changed();
      if (state !== this.last || event === 'check') {
        record(this.context.filesDir, event, this.handle, result.state.phase, result.state.epoch, net.type);
        this.last = state;
      }
      if (result.delay >= 0) {
        this.timer = setTimeout(() => {
          if (!this.closed && generation === this.generation) this.reconcile('retry');
        }, result.delay);
      }
    } catch {
      this.fail();
    }
  }

  private async connect(): Promise<void> {
    const vpn = vpnExtension.createVpnConnection(this.context);
    this.vpn = vpn;
    if (canIUse('SystemCapability.Communication.NetManager.Vpn') && typeof vpn.protectProcessNet === 'function') {
      await vpn.protectProcessNet();
    } else {
      throw new Error('VPN process protection unavailable');
    }
    if (this.closed) return;
    if (this.intent?.current() !== this.session) throw new Error('session cancelled');
    const request = new Preparation();
    request.base = this.context.filesDir;
    request.stopOnNetworkChange = !readFlag(request.base, Preference.Network);
    const stored = await loadSessionProfile(request.base);
    request.profile = stored.profile;
    request.selection = stored.selection;
    this.scenes.version = stored.version;
    if (this.closed || this.intent?.current() !== this.session) throw new Error('session cancelled');
    this.handle = bridge.create();
    const net = refresh(this.handle);
    request.dns = net.dns;
    request.netId = net.netId;
    bridge.prepare(this.handle, JSON.stringify(request));
    const fd = await vpn.create({
      addresses: [link('198.18.0.1', 1, 15), link('fd00::1', 2, 126)],
      routes: [route('0.0.0.0', 1), route('::', 2)],
      dnsAddresses: ['198.18.0.2'], mtu: request.mtu,
      isIPv4Accepted: true, isIPv6Accepted: true
    });
    if (this.closed) {
      await vpn.destroy();
      return;
    }
    // Creation is asynchronous. Re-sample before handing the TUN to the core.
    if (this.intent?.current() !== this.session) throw new Error('session cancelled');
    this.sample();
    bridge.start(this.handle, fd);
    this.events.subscribe(event => this.reconcile(event), () => this.fail());
    this.tick = setInterval(() => this.reconcile('check'), 30000);
    this.reconcile('start');
  }

  private async close(): Promise<void> {
    if (this.closed) return;
    this.closed = true;
    this.changed();
    this.scenes.close();
    this.bus?.close();
    try {
      this.intent?.retire(this.session);
    } catch {
      hilog.warn(0, 'XDialVPN', 'receipt cleanup failed');
    }
    ++this.generation;
    clearTimeout(this.timer);
    clearInterval(this.tick);
    try {
      this.events.stop();
    } catch {
      hilog.warn(0, 'XDialVPN', 'listener cleanup failed');
    }
    const id = this.handle;
    this.handle = 0;
    try {
      if (id) {
        try {
          record(this.context.filesDir, 'stop', id);
        } finally {
          bridge.release(id);
        }
      }
    } finally {
      try {
        await this.vpn?.destroy();
        hilog.info(0, 'XDialVPN', 'destroyed');
      } catch {
        hilog.error(0, 'XDialVPN', 'destroy failed');
      }
    }
  }

  onDestroy(): void {
    this.close().catch(() => hilog.error(0, 'XDialVPN', 'release failed'));
  }
}
