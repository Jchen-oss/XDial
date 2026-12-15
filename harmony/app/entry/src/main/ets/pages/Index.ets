import { vpnExtension } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { Monitor, Network } from '../Network';

@Entry
@Component
struct Index {
  private monitor: Monitor = new Monitor();
  @State net: Network = new Network();
  @State error: string = '';

  @State notice: string = '';
  @State requesting: boolean = false;

  private async request(start: boolean): Promise<void> {
    const want: Want = {
      bundleName: this.getUIContext().getHostContext()!.applicationInfo.name,
      abilityName: 'XDialVpnAbility'
    };
    try {
      if (start) {
        this.requesting = true;
        await vpnExtension.startVpnExtensionAbility(want);
        this.notice = '已提交连接请求';
      } else {
        await vpnExtension.stopVpnExtensionAbility(want);
        this.notice = '已提交断开请求';
      }
    } catch (e) {
      this.notice = start ? '未获得 VPN 授权或启动失败' : '断开请求失败';
    } finally {
      this.requesting = false;
    }
  }

  aboutToAppear(): void {
    this.monitor = new Monitor();
    this.monitor.start((_event, net) => {
      this.net = net;
      this.error = '';
    }, message => this.error = message);
  }

  aboutToDisappear(): void {
    this.monitor.stop();
  }

  build() {
    Column({ space: 16 }) {
      Text('XDial').fontSize(32).fontWeight(FontWeight.Bold)
      Text('系统默认网络').fontSize(16)
      if (this.error) {
        Text(this.error)
      } else if (this.net.index > 0) {
        Text(this.net.type + ' · ' + this.net.name + ' (#' + this.net.index + ')').fontSize(22)
        Text('MTU ' + this.net.facts.mtu + '   ·   DNS ' + this.net.dns.length)
      } else {
        Text('暂无默认网络')
      }
      Button('连接 VPN').enabled(!this.requesting && this.net.index > 0)
        .onClick(() => this.request(true))
      Button('断开 VPN').onClick(() => this.request(false))
      Text(this.notice)
    }.alignItems(HorizontalAlign.Start).padding(32).width('100%')
  }
}
