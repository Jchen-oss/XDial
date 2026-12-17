import { localize } from '../Language';
import { SpeedMode } from '../DisplaySettings';
import { ViewState } from '../SessionHost';
import { Accounts } from './Accounts';
import { dialSize, homeInset, spaciousHome } from '../HomeLayout';
import { Catalog, Choice, Account, Card } from '../Catalog';

// Same 13.2-unit rotary disc as the other XDial clients.
@Component
struct RotaryDial {
  @Prop connected: boolean;
  @Prop diameter: number;
  private step: number = 2 * Math.asin(3.39 / 9.3);
  private first: number = 47.5 * Math.PI / 180 + Math.asin(2.89 / 4.65);
  private angles: number[] = [0, 1, 2, 3, 4, 5].map((n: number) => this.first + n * this.step);

  build() {
    Stack() {
      ForEach(this.angles, (a: number) => {
        Circle({ width: this.diameter / 6, height: this.diameter / 6 })
          .fill(this.connected ? $r('app.color.dial_face') : $r('app.color.dial_ink'))
          .translate({ x: this.diameter * 4.65 / 13.2 * Math.cos(a), y: this.diameter * 4.65 / 13.2 * Math.sin(a) })
      })
      Rect({ width: this.diameter * 2.82 / 13.2, height: this.diameter / 11, radius: this.diameter / 22 })
        .fill(this.connected ? $r('app.color.dial_face') : $r('app.color.dial_ink'))
        .rotate({ angle: 47.5 }).translate({ x: this.diameter * 0.248, y: this.diameter * 0.270 })
      Stack() {
        SymbolGlyph($r('sys.symbol.power')).fontSize(this.diameter * 0.16)
          .fontColor([this.connected ? $r('app.color.dial_face') : $r('app.color.dial_ink')])
      }.width(this.diameter * 0.36).height(this.diameter * 0.36).borderRadius(this.diameter / 2)
      .backgroundColor(this.connected ? '#33FFFFFF' : $r('app.color.surface_muted'))
    }.width(this.diameter).height(this.diameter).borderRadius(this.diameter / 2)
    .backgroundColor(this.connected ? $r('app.color.success') : $r('app.color.dial_face'))
    .border({ width: 2, color: this.connected ? $r('app.color.success') : $r('app.color.hairline') })
  }
}

@Component
export struct Home {
  @Consume lang: string;
  private tr(zh: string, en: string): string { return this.lang === 'en' ? en : zh; }
  private local(value: string): string { return localize(value, this.lang); }
  @Prop session: ViewState;
  @Prop saved: Catalog;
  @Prop wide: boolean;
  @Prop mode: SpeedMode;
  @Prop hint: string;
  @Prop enabledDial: boolean;
  @Prop busy: boolean;
  @Prop message: string;
  dial: () => void = () => {};
  select: (index: number) => void = () => {};
  settings: () => void = () => {};
  @Prop automatic: boolean;
  @Prop autoNote: string;
  @Prop expanded: boolean;
  @Prop widthVp: number;
  @Prop heightVp: number;
  @Prop required: Account;
  toggle: (on: boolean) => void = () => {};
  expand: () => void = () => {};
  account: (item: Account) => void = () => {};

  private diameter(): number {
    return dialSize(this.widthVp, this.heightVp);
  }

  private chooseScene(index: number, name: string): void {
    if (this.busy || this.session.switching || index === this.active()) return;
    if (!this.session.connected) {
      this.select(index);
      return;
    }
    const epoch = this.session.diagnostics?.epoch;
    this.getUIContext().showAlertDialog({
      title: this.tr('切换到「' + name + '」？', 'Switch to “' + name + '”?'),
      message: this.tr('新场景准备好后接手，正在进行的下载或通话可能会短暂中断。',
        'The new scenario takes over once ready. Downloads or calls may be briefly interrupted.'),
      primaryButton: { value: this.tr('取消', 'Cancel'), action: () => {} },
      secondaryButton: { value: this.tr('切换', 'Switch'), action: () => {
        if (this.session.connected && this.session.diagnostics?.epoch === epoch) this.select(index);
      } }
    });
  }

  private active(): number {
    return this.session.connected ? this.session.scenarios.selected :
      this.saved.scenarios.findIndex((s: Choice) => s.id === this.saved.selected) + 1;
  }

  private selectedName(): string {
    const index = this.active() - 1;
    if (this.session.connected) return this.session.scenarios.labels[index] || this.tr('未选择场景', 'No scenario selected');
    const s = this.saved.scenarios[index];
    return s?.name || s?.id || this.tr('未选择场景', 'No scenario selected');
  }

  private summary(card: Card): string {
    if (!card?.target) return this.tr('还没有设置出口', 'No exit set yet');
    if (card.count) return card.count.toString() + this.tr(' 条分流规则，其余走', ' rules, otherwise via ') + card.target;
    return card.target === '直连' ? this.tr('全部流量直连', 'All traffic direct') : this.tr('全部流量走', 'All traffic via ') + card.target;
  }

  private glyph(icon: string): string {
    switch (icon) {
      case 'office': return '▦';
      case 'travel': return '✈';
      case 'harbor': case 'hongkong': return '⚓';
      default: return '◎';
    }
  }

  @Builder
  speed(download: boolean) {
    Row({ space: 6 }) {
      Text(download ? '↓' : '↑').fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink_secondary'))
      Text(this.mode === SpeedMode.Bits ? (download ? this.session.downBits : this.session.upBits) :
        (download ? this.session.down : this.session.up))
        .fontSize(14).fontColor($r('app.color.ink_secondary')).fontFeature('tnum on')
        .maxLines(1).minFontSize(11).maxFontSize(14)
    }
  }

  @Builder
  connection() {
    Column({ space: 18 }) {
      Column() {
        Button({ type: ButtonType.Circle }) {
          RotaryDial({ connected: this.session.connected, diameter: this.diameter() })
        }.width(this.diameter()).height(this.diameter()).backgroundColor(Color.Transparent)
        .enabled(this.enabledDial).onClick(this.dial)
        .accessibilityText(this.session.canStop ? this.tr('断开 VPN', 'Disconnect VPN') : this.tr('连接 VPN', 'Connect VPN'))
      }.padding({ top: this.diameter() < 200 ? 10 : 26, bottom: this.diameter() < 200 ? 4 : 14 })
      Column({ space: 6 }) {
        Text(this.local(this.session.title)).fontSize(30).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
          .textAlign(TextAlign.Center).maxLines(2).minFontSize(22).maxFontSize(30)
        Text(this.session.connected ? this.session.duration : this.local(this.hint)).fontSize(15)
          .constraintSize({ minHeight: 22 }).fontFeature('tnum on').fontColor($r('app.color.ink_secondary'))
          .textAlign(TextAlign.Center)
      }
      if (this.session.connected && this.mode !== SpeedMode.Hidden) {
        Row({ space: 14 }) {
          this.speed(true)
          this.speed(false)
        }.padding({ left: 14, right: 14, top: 6, bottom: 6 }).borderRadius(16)
        .backgroundColor($r('app.color.surface_muted')).accessibilityGroup(true)
      } else if (this.session.canStart && this.required.id && !this.required.user) {
        Button(this.tr('登录', 'Sign in to ') + (this.required.name || this.tr('VPN 账号', 'VPN Account'))).height(48).width('100%')
          .fontColor($r('app.color.surface')).backgroundColor($r('app.color.accent'))
          .onClick(() => this.account(this.required))
      }
    }.width('100%')
  }

  @Builder
  scenario(label: string, index: number, selected: boolean) {
    Row({ space: 14 }) {
      Text(this.glyph(this.saved.cards[index - 1]?.icon || '')).width(44).height(44)
        .textAlign(TextAlign.Center).fontSize(18).borderRadius(13)
        .fontColor(selected ? $r('app.color.surface') : $r('app.color.accent'))
        .backgroundColor(selected ? $r('app.color.accent') : $r('app.color.surface_muted'))
      Column({ space: 3 }) {
        Text(label).fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        Text(this.summary(this.saved.cards[index - 1])).fontSize(14).fontColor($r('app.color.ink_secondary'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (index === this.session.switching) {
        LoadingProgress().width(22).height(22)
      } else {
        Radio({ value: index.toString(), group: 'scenario' }).checked(selected)
          .radioStyle({ checkedBackgroundColor: $r('app.color.accent'), uncheckedBorderColor: $r('app.color.hairline'),
            indicatorColor: $r('app.color.surface') }).hitTestBehavior(HitTestMode.None)
      }
    }.width('100%').padding(16).backgroundColor($r('app.color.surface')).borderRadius(22)
    .border({ width: selected ? 1.5 : 0, color: $r('app.color.accent') })
    .accessibilityGroup(true).enabled(!this.busy && this.session.switching === 0)
    .onClick(() => this.chooseScene(index, label))
  }

  @Builder
  routing() {
    Column({ space: this.wide && this.heightVp < 400 ? 12 : 22 }) {
      Column({ space: 10 }) {
        if (this.saved.scenarios.length > 1) {
          Row({ space: 8 }) {
            Text(this.tr('上网方式', 'Routing')).fontSize(15).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink_secondary'))
            .layoutWeight(1)
            Text(this.tr('自动', 'Auto')).fontSize(14).fontColor($r('app.color.ink_secondary'))
            Toggle({ type: ToggleType.Switch, isOn: this.automatic }).selectedColor($r('app.color.success'))
              .accessibilityText(this.tr('自动选场景', 'Choose scenario automatically')).enabled(!this.busy && !this.session.switching)
              .onChange((on: boolean) => this.toggle(on))
          }.width('100%')
        }
        if (this.automatic && this.saved.scenarios.length > 1) {
          Column({ space: 8 }) {
            Text(this.tr('当前选择', 'Current selection')).fontSize(12).fontColor($r('app.color.ink_secondary'))
            Text(this.selectedName()).fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
            if (this.autoNote) {
              Text(this.local(this.autoNote)).fontSize(13).fontColor($r('app.color.ink_secondary'))
            }
            Row() {
              Text(this.expanded ? this.tr('收起场景', 'Hide scenarios') : this.tr('展开场景 · 手动调整', 'Show scenarios · Adjust manually'))
                .fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.accent'))
              Blank()
              SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
                .fontSize(13).fontColor([$r('app.color.accent')])
            }.width('100%')
          }.width('100%').padding(16).alignItems(HorizontalAlign.Start).borderRadius(22)
          .backgroundColor($r('app.color.surface')).accessibilityGroup(true)
          .accessibilityDescription(this.expanded ? this.tr('已展开', 'Expanded') : this.tr('已收起', 'Collapsed')).onClick(this.expand)
        }
        if (!this.automatic || this.expanded || this.saved.scenarios.length === 1) {
          ForEach(this.saved.scenarios, (s: Choice, i: number) => {
            this.scenario(s.name || s.id, i + 1, i + 1 === this.active())
          }, (s: Choice, i: number) => JSON.stringify([s.id, s.name, i, this.active(), this.saved.cards[i]]))
        }
        if (!this.saved.scenarios.length && !this.busy) {
          Column({ space: 10 }) {
            Text(this.tr('还没有场景', 'No scenarios yet')).fontSize(17).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
            Text(this.tr('场景决定哪些网站走哪条线路。请导入配置或使用直连。', 'Scenarios control how traffic is routed. Import a configuration or choose Direct.'))
              .fontSize(14).fontColor($r('app.color.ink_secondary'))
            Button(this.tr('配置上网方式', 'Configure routing')).height(44).fontColor($r('app.color.surface'))
              .backgroundColor($r('app.color.accent')).onClick(this.settings)
          }.width('100%').padding(16).borderRadius(22).alignItems(HorizontalAlign.Start)
          .backgroundColor($r('app.color.surface'))
        }
        if (this.session.notice || this.message) {
          Text(this.local(this.session.notice || this.message)).fontSize(14).fontColor($r('app.color.warning'))
        }
      }.width('100%').alignItems(HorizontalAlign.Start)
      if (this.saved.accounts.length) {
        Accounts({ items: this.saved.accounts, blocked: this.busy || !!this.session.switching, open: this.account })
      }
    }.width('100%')
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Row() {
          Text('XDial').fontSize(22).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink')).layoutWeight(1)
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.gearshape')).fontSize(20).fontColor([$r('app.color.accent')])
          }.width(44).height(44).backgroundColor($r('app.color.surface')).accessibilityText(this.tr('设置', 'Settings'))
          .enabled(!this.busy).onClick(this.settings)
        }.width('100%')
        Column() {
          if (this.wide) {
            Row({ space: this.widthVp >= 960 ? 44 : 32 }) {
              Column() { this.connection() }.layoutWeight(1)
              Column() { this.routing() }.layoutWeight(1)
                .padding({ top: spaciousHome(this.widthVp, this.heightVp) ? 34 : 26 })
            }.width('100%').alignItems(VerticalAlign.Top)
          } else {
            Column({ space: 22 }) {
              this.connection()
              this.routing()
            }.width('100%')
          }
        }.width('100%').justifyContent(FlexAlign.Center)
        .constraintSize({ minHeight: spaciousHome(this.widthVp, this.heightVp) ? this.heightVp - 108 : 0 })
      }.width('100%').constraintSize({ maxWidth: this.wide ? 1060 :
        (spaciousHome(this.widthVp, this.heightVp) ? 580 : 560) })
      .padding({ top: this.wide && this.heightVp < 400 ? 14 : 24, bottom: 28, left: homeInset(this.widthVp, this.heightVp),
        right: homeInset(this.widthVp, this.heightVp) })
    }.width('100%').height('100%').align(Alignment.Top)
  }
}
