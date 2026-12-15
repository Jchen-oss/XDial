import { VpnExtensionAbility, vpnExtension, connection } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import bridge from 'libxdialbridge.so';
import { refresh } from '../Network';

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

  onCreate(want: Want): void {
    this.connect().catch(async (e: Error) => {
      if (this.closed) return;
      hilog.error(0, 'XDialVPN', 'start failed %{public}s', e.message);
      await this.close().catch(() => hilog.error(0, 'XDialVPN', 'release failed'));
      try {
        await vpnExtension.stopVpnExtensionAbility(want);
      } catch {
        hilog.error(0, 'XDialVPN', 'extension stop failed');
      }
    });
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
    request.profile = fileIo.readTextSync(request.base + '/pr05-direct.json');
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
    bridge.start(this.handle, fd);
    hilog.info(0, 'XDialVPN', 'Direct started MTU %{public}d', request.mtu);
  }

  private async close(): Promise<void> {
    if (this.closed) return;
    this.closed = true;
    const id = this.handle;
    this.handle = 0;
    try {
      if (id) {
        try {
          hilog.info(0, 'XDialVPN', 'traffic %{public}s', bridge.traffic(id));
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
