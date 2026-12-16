import { SessionHost, ViewState } from '../SessionHost';
import { Monitor, Network } from '../Network';

@Entry
@Component
struct Index {
  private monitor: Monitor = new Monitor();
  @State net: Network = new Network();
  @State error: string = '';

  @State session: ViewState = new ViewState();
  private host?: SessionHost;

  onPageShow(): void { this.host?.show(); }
  onPageHide(): void { this.host?.hide(); }

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext()!;
    this.host = new SessionHost(ctx.filesDir, ctx.applicationInfo.name, state => this.session = state);
    this.host.open();
    this.monitor = new Monitor();
    this.monitor.start((_event, net) => {
      this.net = net;
      this.error = '';
    }, message => this.error = message);
  }

  aboutToDisappear(): void {
    this.host?.close();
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
      Button('连接 VPN').enabled(this.session.canStart && this.net.index > 0)
        .onClick(() => this.host?.start())
      Button('断开 VPN').enabled(this.session.canStop).onClick(() => this.host?.stop())
      Text(this.session.title)
      Text(this.session.detail)
    }.alignItems(HorizontalAlign.Start).padding(32).width('100%')
  }
}
