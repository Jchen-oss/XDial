import { picker } from '@kit.CoreFileKit';
import { hasProfile, importProfile } from '../Profile';
import { SessionHost, ViewState } from '../SessionHost';
import { Monitor, Network } from '../Network';

@Entry
@Component
struct Index {
  @State saved: boolean = false;
  @State importing: boolean = false;
  @State notice: string = '';

  private async selectProfile(): Promise<void> {
    if (this.importing) return;
    this.importing = true;
    this.notice = '';
    try {
      const ctx = this.getUIContext().getHostContext()!;
      const files = await new picker.DocumentViewPicker(ctx).select({ maxSelectNumber: 1 });
      if (!files.length) return;
      await importProfile(ctx.filesDir, files[0]);
      this.saved = true;
      this.notice = '已加密保存，下次连接生效';
    } catch {
      this.notice = '导入失败，请检查文件、配置格式和大小（最多 64 KiB）';
    } finally {
      this.importing = false;
    }
  }

  private monitor: Monitor = new Monitor();
  @State net: Network = new Network();
  @State error: string = '';

  @State session: ViewState = new ViewState();
  private host?: SessionHost;

  onPageShow(): void { this.host?.show(); }
  onPageHide(): void { this.host?.hide(); }

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext()!;
    this.saved = hasProfile(ctx.filesDir);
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
      Button(this.saved ? '替换 Profile' : '导入 Profile').enabled(!this.importing)
        .onClick(() => this.selectProfile())
      if (this.notice) { Text(this.notice) }
      Button('连接 VPN').enabled(this.saved && !this.importing && this.session.canStart && this.net.index > 0)
        .onClick(() => {
          this.notice = '';
          this.host?.start();
        })
      Button('断开 VPN').enabled(this.session.canStop).onClick(() => this.host?.stop())
      Text(this.session.title)
      Text(this.session.detail)
      if (this.session.scenarios.selected > 0) {
        Text('当前场景 · ' + this.session.scenarios.labels[this.session.scenarios.selected - 1])
        List({ space: 8 }) {
          ForEach(this.session.scenarios.labels, (label: string, index: number) => {
            ListItem() {
              Button(label).enabled(index + 1 !== this.session.scenarios.selected)
                .onClick(() => this.host?.select(index + 1))
            }
          }, (label: string, index: number) => index.toString() + label)
        }.layoutWeight(1).width('100%')
      }
      if (this.session.notice) { Text(this.session.notice) }
    }.alignItems(HorizontalAlign.Start).padding(32).width('100%').height('100%')
  }
}
