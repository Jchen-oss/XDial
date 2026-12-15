import { Monitor, Network } from '../Network';

@Entry
@Component
struct Index {
  private monitor: Monitor = new Monitor();
  @State net: Network = new Network();
  @State error: string = '';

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
    }.alignItems(HorizontalAlign.Start).padding(32).width('100%')
  }
}
