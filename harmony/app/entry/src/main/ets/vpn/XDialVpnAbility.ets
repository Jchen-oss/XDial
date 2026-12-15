import { VpnExtensionAbility, vpnExtension, connection } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import bridge from 'libxdialbridge.so';
import { Network, NetworkEvents, refresh } from '../Network';
import { record } from './RecoveryLog';

interface Lease {
  epoch: number;
  phase: string;
}

interface Recovery {
  state: Lease;
  delay: number;
}

class Preparation {
  profile: string = '';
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

  onCreate(want: Want): void {
    this.want = want;
    this.connect().catch(() => this.fail());
  }

  private async fail(): Promise<void> {
    if (this.closed) return;
    record(this.context.filesDir, 'failed');
    await this.close().catch(() => hilog.error(0, 'XDialVPN', 'release failed'));
    try {
      if (this.want) await vpnExtension.stopVpnExtensionAbility(this.want);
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
      if (state !== this.last || event === 'check') {
        record(this.context.filesDir, event + ' ' + state + ' ' + bridge.traffic(this.handle));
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
    const request = new Preparation();
    request.base = this.context.filesDir;
    request.profile = fileIo.readTextSync(request.base + '/vpn-profile.json');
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
    this.sample();
    bridge.start(this.handle, fd);
    this.events.subscribe(event => this.reconcile(event), () => this.fail());
    this.tick = setInterval(() => this.reconcile('check'), 30000);
    this.reconcile('start');
  }

  private async close(): Promise<void> {
    if (this.closed) return;
    this.closed = true;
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
          record(this.context.filesDir, 'stop ' + bridge.traffic(id));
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
