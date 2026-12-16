import { SpeedMode } from '../DisplaySettings';
import { ViewState } from '../SessionHost';

@Component
export struct SettingsCard {
  @Prop session: ViewState;
  @Prop mode: SpeedMode;
  @Prop error: string;
  choose: (mode: SpeedMode) => void = () => {};
  @State expanded: boolean = false;

  @Builder
  option(label: string, value: SpeedMode) {
    Button(label).layoutWeight(1).height(44).fontSize(14)
      .backgroundColor(this.mode === value ? '#00685F' : '#F1F6F6')
      .fontColor(this.mode === value ? Color.White : '#18333B')
      .accessibilityText(label + (this.mode === value ? '，已选中' : ''))
      .onClick(() => this.choose(value))
  }

  @Builder
  item(label: string, value: string) {
    Row({ space: 12 }) {
      Text(label).fontSize(14).fontColor('#546D75')
      Text(value).fontSize(15).fontColor('#18333B').layoutWeight(1).textAlign(TextAlign.End)
    }.width('100%').accessibilityGroup(true)
  }

  build() {
    Column({ space: 12 }) {
      Text('设置').fontSize(18).fontWeight(FontWeight.Medium).fontColor('#18333B')
      Text('首页实时速率').fontSize(14).fontColor('#546D75')
      Row({ space: 6 }) {
        this.option('字节/秒', SpeedMode.Bytes)
        this.option('比特/秒', SpeedMode.Bits)
        this.option('隐藏', SpeedMode.Hidden)
      }.width('100%')
      if (this.error) {
        Text(this.error).fontSize(14).fontColor('#865410')
      }
      Divider().color('#DCE8E8')
      Row() {
        Text('基础诊断').fontSize(18).fontWeight(FontWeight.Medium).fontColor('#18333B')
        Blank()
        Text(this.expanded ? '收起  −' : '展开  +').fontSize(14).fontColor('#00685F')
      }.width('100%').constraintSize({ minHeight: 44 }).accessibilityGroup(true)
      .onClick(() => this.expanded = !this.expanded)
      if (this.expanded) {
        this.item('会话状态', this.session.title)
        if (this.session.diagnostics) {
          this.item('扩展所见网络', this.session.diagnostics.network)
          this.item('连接代次', this.session.diagnostics.epoch.toString())
          if (this.session.connected) {
            this.item('当前场景', this.session.scenarios.selected > 0 ?
              '第 ' + this.session.scenarios.selected.toString() + ' 个' : '—')
            this.item('连接时长', this.session.duration || '—')
            this.item('核心下载计数', this.session.diagnostics.downloaded)
            this.item('核心上传计数', this.session.diagnostics.uploaded)
            Text('计数从当前核心创建时开始累计，包含切换前的流量。')
              .fontSize(13).fontColor('#546D75')
          }
        } else {
          Text('暂无已核对的 VPN 会话数据').fontSize(14).fontColor('#546D75')
        }
      }
    }.width('100%').padding(18).borderRadius(22).backgroundColor(Color.White)
    .alignItems(HorizontalAlign.Start)
  }
}
