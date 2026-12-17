import { localize, writeLanguage } from '../Language';
import { dataUseIntro, dataUseSections, NoticeSection } from '../DataUse';
import { LocationPage } from './LocationPage';
import { ScenePlace, writePlaces } from '../LocationScenes';
import { systemShare } from '@kit.ShareKit';
import { Accounts, AccountEditor } from './Accounts';
import { notificationManager } from '@kit.NotificationKit';
import { picker } from '@kit.CoreFileKit';
import { bundleManager, common } from '@kit.AbilityKit';
import { readFlag, Preference, saveFlag, SpeedMode, saveMode } from '../DisplaySettings';
import { Account, Catalog, directProfile, exportDocument } from '../Catalog';
import { hasProfile, importProfile, storeProfile } from '../Profile';
import { ViewState, diagnosticReport } from '../SessionHost';
import { DiagnosticPage } from './DiagnosticPage';
import { Resources } from './Resources';

class RowArgs {
  title: string = '';
  active: boolean = true;
  action: () => void = () => {};
  glyph?: string;
  icon?: Resource;
  hideChevron?: boolean;
}
class ToggleArgs { title: string = ''; on: boolean = false; change: (on: boolean) => void = () => {}; }
class NoteArgs { text: string = ''; }

export enum Pane {
  Location = '地点场景',
  Home = '首页',
  Account = 'VPN 账号',
  General = '设置',
  Resources = '线路与规则',
  Diagnostics = '诊断信息',
  Privacy = '数据使用说明'
}

@Component
export struct Settings {
  private local(value: string): string { return localize(value, this.lang); }
  @Consume lang: string;
  @Link places: ScenePlace[];
  @Link locationEnabled: boolean;
  chooseScene: (id: string) => Promise<void> = async () => {};
  @Prop shortSettings: boolean;
  probe: () => void = () => {};
  locationChanged: () => void = () => {};
  @State sceneTarget: string = '';
  private tr(zh: string, en: string): string { return this.lang === 'en' ? en : zh; }

  private setLanguage(value: string): void {
    try {
      writeLanguage(this.dir, value);
      this.lang = value;
    } catch {
      this.notice = this.tr('无法保存语言偏好', 'Could not save language preference');
    }
  }

  private openSettingsGroup(group: string): void {
    if (this.busy || this.resourceOpen) return;
    this.sceneTarget = '';
    this.notice = '';
    if (group === 'lines') this.pane = Pane.Resources;
    else if (group === 'diag') this.pane = Pane.Diagnostics;
    else if (group === 'location') this.pane = Pane.Location;
    else this.pane = Pane.General;
  }

  private isSettingsGroupSelected(group: string): boolean {
    return (group === 'general' && this.pane === Pane.General) || (group === 'location' && this.pane === Pane.Location) ||
      (group === 'diag' && this.pane === Pane.Diagnostics) || (group === 'lines' && this.pane === Pane.Resources);
  }

  @Prop account: Account;
  openAccount: (item: Account) => void = () => {};
  back: () => void = () => {};
  @Link resourceOpen: boolean;
  @Link pane: Pane;
  @Link mode: SpeedMode;
  @Link launch: boolean;
  @Link recover: boolean;
  @Link busy: boolean;
  @Link notice: string;
  @Prop session: ViewState;
  @Prop saved: Catalog;
  @Prop wide: boolean;
  @Prop network: string;
  reload: () => Promise<void> = async () => {};
  recovery: (value: boolean) => void = () => {};
  private dir: string = '';
  @State networkReconnect: boolean = true;
  @State dropNotice: boolean = false;
  @State sceneNotice: boolean = false;
  @State version: string = '';

  aboutToAppear(): void {
    this.dir = this.getUIContext().getHostContext()!.filesDir;
    try {
      this.networkReconnect = readFlag(this.dir, Preference.Network);
      this.dropNotice = readFlag(this.dir, Preference.DropNotice);
      this.sceneNotice = readFlag(this.dir, Preference.SceneNotice);
    } catch {
      this.notice = '无法读取通知偏好';
    }
    this.version = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).versionName;
  }

  private setMode(mode: SpeedMode): void {
    try {
      saveMode(this.dir, mode);
      this.mode = mode;
      this.notice = '';
    } catch {
      this.notice = '保存失败，已保留原设置';
    }
  }

  private flagValue(key: Preference): boolean {
    switch (key) {
      case Preference.DropNotice: return this.dropNotice;
      case Preference.SceneNotice: return this.sceneNotice;
      case Preference.Network: return this.networkReconnect;
      case Preference.Launch: return this.launch;
      default: return this.recover;
    }
  }

  private async toggle(key: Preference, value: boolean): Promise<void> {
    if (this.flagValue(key) === value) return;
    if (key === Preference.DropNotice || key === Preference.SceneNotice) {
      if (key === Preference.DropNotice) this.dropNotice = value;
      else this.sceneNotice = value;
      try {
        if (value && !await notificationManager.isNotificationEnabled()) {
          const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
          await notificationManager.requestEnableNotification(ctx);
          if (!await notificationManager.isNotificationEnabled()) throw new Error('disabled');
        }
        saveFlag(this.dir, key, value);
        this.notice = '';
      } catch {
        if (key === Preference.DropNotice) this.dropNotice = !value;
        else this.sceneNotice = !value;
        this.notice = '通知设置未保存，请检查系统通知权限';
      }
      return;
    }
    try {
      saveFlag(this.dir, key, value);
      if (key === Preference.Launch) this.launch = value;
      else if (key === Preference.Network) this.networkReconnect = value;
      else {
        this.recover = value;
        this.recovery(value);
      }
      this.notice = '';
    } catch {
      this.notice = '保存失败，请重试';
    }
  }

  private async transfer(action: string): Promise<void> {
    if (this.busy || (action !== 'export' && !this.session.canStart)) return;
    this.busy = true;
    this.notice = '';
    try {
      const pickerView = new picker.DocumentViewPicker(this.getUIContext().getHostContext()!);
      if (action === 'export') {
        const targets = await pickerView.save({ newFileNames: ['XDial.json'] });
        if (!targets.length) return;
        await exportDocument(this.dir, targets[0]);
        this.notice = '已导出脱敏配置';
        return;
      }
      if (action === 'import') {
        const files = await pickerView.select({ maxSelectNumber: 1 });
        if (!files.length) return;
        await importProfile(this.dir, files[0]);
        this.notice = '已导入并加密保存';
      } else {
        await storeProfile(this.dir, directProfile());
        this.notice = '已设置为直连';
      }
      this.places = [];
      try {
        writePlaces(this.dir, []);
      } catch {
        this.locationEnabled = false;
        saveFlag(this.dir, Preference.Location, false);
        this.notice = this.tr('配置已更新，无法清除旧地点，已停用地点场景。', 'Configuration updated. Could not clear places. Location scenarios disabled.');
      }
      this.locationChanged();
      await this.reload();
    } catch {
      this.notice = action === 'export' ? '导出失败，请检查保存位置' : '保存失败，请检查配置格式、凭据和文件大小（最多 64 KiB）';
    } finally {
      this.busy = false;
    }
  }

  private replace(action: string): void {
    if (this.busy || !this.session.canStart) return;
    if (!hasProfile(this.dir)) {
      this.transfer(action);
      return;
    }
    this.getUIContext().showAlertDialog({
      title: action === 'import' ? this.tr('替换当前配置？', 'Replace configuration?') : this.tr('恢复默认配置？', 'Restore defaults?'),
      message: action === 'import' ? this.tr('新配置校验通过后将替换现有线路、规则和场景。', 'The validated configuration will replace your lines, rules and scenarios.') :
        this.tr('这会清除当前线路、规则和场景，只保留直连。此操作无法撤销。', 'This permanently removes all lines, rules and scenarios except Direct.'),
      primaryButton: { value: this.tr('取消', 'Cancel'), action: () => {} },
      secondaryButton: { value: this.tr('继续', 'Continue'), fontColor: $r('app.color.danger'), action: () => this.transfer(action) }
    });
  }

  private async privacy(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await ctx.openLink('https://xindong.github.io/XDial/privacy/');
    } catch {
      this.notice = '无法打开隐私政策';
    }
  }

  private async shareDiagnostics(): Promise<void> {
    try {
      const data = new systemShare.SharedData({ utd: 'general.plain-text',
        content: diagnosticReport(this.session, this.network), title: 'XDial Diagnostics' });
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await new systemShare.ShareController(data).show(ctx, {});
    } catch {
      this.notice = '无法打开分享面板';
    }
  }

  @Builder
  settingsRow(args: RowArgs) {
    Row({ space: 8 }) {
      if (args.icon) {
        this.settingsIcon(args.icon, $r('app.color.accent'))
      } else if (args.glyph) {
        this.settingsGlyph(args.glyph)
      }
      Text(args.title).fontColor($r('app.color.ink')).layoutWeight(1)
      if (!args.hideChevron) {
        Text('›').fontSize(20).fontColor($r('app.color.ink_secondary')).accessibilityLevel('no')
      }
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .backgroundColor($r('app.color.surface')).borderRadius(12).enabled(args.active).opacity(args.active ? 1 : 0.5)
      .accessibilityGroup(true).accessibilityText(args.title).onClick(args.action)
  }

  @Builder
  settingsGlyph(glyph: string) {
    Text(glyph).width(28).textAlign(TextAlign.Center).fontSize(20)
      .fontColor($r('app.color.accent')).accessibilityLevel('no')
  }

  @Builder
  settingsIcon(icon: Resource, tint: Resource) {
    Row() {
      SymbolGlyph(icon).fontSize(20).fontColor([tint]).accessibilityLevel('no')
    }.width(28).justifyContent(FlexAlign.Center)
  }

  @Builder
  settingsHeading(args: NoteArgs) {
    Text(args.text).fontSize(this.wide ? 16 : 14)
      .fontWeight(this.wide ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.wide ? $r('app.color.ink') : $r('app.color.ink_secondary'))
      .padding({ left: this.wide ? 0 : 12 })
  }

  @Builder
  settingsDivider() {
    Divider().margin({ left: this.wide ? 0 : 16, right: this.wide ? 0 : 16 })
  }

  @Builder
  footnote(args: NoteArgs) {
    Text(args.text).fontSize(13).fontColor($r('app.color.ink_secondary')).padding({ left: 4, right: 4 })
  }

  @Builder
  toggleRow(args: ToggleArgs) {
    Row() {
      Text(args.title).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: args.on })
        .selectedColor(this.wide ? $r('sys.color.ohos_id_color_emphasize') : $r('app.color.accent'))
        .accessibilityText(args.title).onChange(args.change)
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
  }

  @Builder
  dangerRow(args: RowArgs) {
    Row({ space: 8 }) {
      if (args.glyph) { this.settingsGlyph(args.glyph) }
      Text(args.title).fontColor($r('app.color.danger')).layoutWeight(1)
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .enabled(args.active).opacity(args.active ? 1 : 0.5).accessibilityGroup(true).accessibilityText(args.title)
      .onClick(args.action)
  }

  @Builder
  settingsContent() {
    Column({ space: 18 }) {
      if (this.saved.accounts.length) {
        Accounts({ items: this.saved.accounts, compact: true, blocked: this.busy, open: this.openAccount })
      }
      Column({ space: 8 }) {
        this.settingsHeading({ text: this.tr('连接', 'Connection') })
        Column() {
          this.toggleRow({ title: this.tr('打开 XDial 后自动连接', 'Connect when XDial opens'), on: this.launch, change: (on: boolean) => this.toggle(Preference.Launch, on) })
          this.settingsDivider()
          this.toggleRow({ title: this.tr('掉线后自动重连', 'Reconnect after a drop'), on: this.recover, change: (on: boolean) => this.toggle(Preference.Recover, on) })
          this.settingsDivider()
          this.toggleRow({ title: this.tr('换网络后自动连回', 'Reconnect when the network changes'), on: this.networkReconnect, change: (on: boolean) => this.toggle(Preference.Network, on) })
          if (!this.wide) {
            this.settingsDivider()
            this.settingsRow({ title: this.tr('地点场景', 'Location Scenarios'), active: !this.busy,
              action: () => { this.openSettingsGroup('location'); } })
            this.settingsDivider()
            Row({ space: 8 }) {
              Text(this.tr('当前状态', 'Current status')).layoutWeight(1)
              Text(this.local(this.session.title))
                .fontColor($r('app.color.ink_secondary'))
            }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
          }
        }.backgroundColor($r('app.color.surface')).borderRadius(this.wide ? 16 : 22)
        this.footnote({ text: this.tr('打开 XDial 时连接一次；手动断开后，切到后台再回来不会重新连接。关闭自动重连后，VPN 进程意外退出或网络中断时不再自动恢复，连接会直接结束。', 'XDial connects once when it opens; after a manual disconnect, returning to it does not reconnect. With the reconnect switches off, an unexpected VPN exit or a network loss ends the connection instead of recovering it.') })
      }.alignItems(HorizontalAlign.Start).width('100%')
      Column({ space: 8 }) {
        this.settingsHeading({ text: this.tr('通知', 'Notifications') })
        Column() {
          this.toggleRow({ title: this.tr('意外断线与重连时通知', 'Notify on unexpected disconnect and reconnect'), on: this.dropNotice, change: (on: boolean) => { this.toggle(Preference.DropNotice, on); } })
          this.settingsDivider()
          this.toggleRow({ title: this.tr('场景切换时通知', 'Notify on scenario change'), on: this.sceneNotice, change: (on: boolean) => { this.toggle(Preference.SceneNotice, on); } })
        }.backgroundColor($r('app.color.surface')).borderRadius(this.wide ? 16 : 22)
      }.alignItems(HorizontalAlign.Start).width('100%')
      Column({ space: 8 }) {
        this.settingsHeading({ text: this.tr('高级', 'Advanced') })
        Column() {
          if (this.wide) {
            this.settingsRow({ title: this.tr('场景出口', 'Scenario Exits'), active: !this.busy && !!this.saved.selected, action: () => { this.sceneTarget = this.saved.selected; this.pane = Pane.Resources; } })
          } else {
            this.settingsRow({ title: this.tr('线路与规则', 'Lines & Rules'), icon: $r('sys.symbol.slider_horizontal_2'), active: !this.busy,
              action: () => { this.openSettingsGroup('lines'); } })
          }
          this.settingsDivider()
          this.settingsRow({ title: this.tr('导出配置', 'Export Configuration'), glyph: this.wide ? undefined : '⇧', hideChevron: !this.wide, active: !this.busy && !!this.saved.scenarios.length, action: () => { this.transfer('export'); } })
          this.settingsDivider()
          this.settingsRow({ title: this.tr('导入配置', 'Import Configuration'), glyph: this.wide ? undefined : '⇩', hideChevron: !this.wide, active: !this.busy && this.session.canStart, action: () => { this.replace('import'); } })
          this.settingsDivider()
          Row({ space: 8 }) {
            if (!this.wide) { this.settingsGlyph('⇅') }
            Text(this.tr('首页实时速率', 'Live speed')).layoutWeight(1)
            Text(this.mode === SpeedMode.Bytes ? this.tr('字节/秒', 'Bytes/s') :
              (this.mode === SpeedMode.Bits ? this.tr('比特/秒', 'Bits/s') : this.tr('隐藏', 'Hidden')))
              .fontColor($r('app.color.ink_secondary'))
            Text('›').fontSize(20).fontColor($r('app.color.ink_secondary'))
          }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16 })
          .bindMenu([
            { value: this.tr('字节/秒', 'Bytes/s'), action: () => this.setMode(SpeedMode.Bytes) } as MenuElement,
            { value: this.tr('比特/秒', 'Bits/s'), action: () => this.setMode(SpeedMode.Bits) } as MenuElement,
            { value: this.tr('隐藏', 'Hidden'), action: () => this.setMode(SpeedMode.Hidden) } as MenuElement
          ])
        }.backgroundColor($r('app.color.surface')).borderRadius(this.wide ? 16 : 22)
        this.footnote({ text: this.session.canStart ? this.tr('一般不用改。导出的文件不含账号和密码。', 'You rarely need these. Exports never include accounts or passwords.') :
          this.tr('一般不用改。导出的文件不含账号和密码。断开连接后才能导入。', 'You rarely need these. Exports never include accounts or passwords. Disconnect before importing.') })
      }.alignItems(HorizontalAlign.Start).width('100%')
      if (this.wide) { this.resetSettingsSection() }
      Column({ space: 8 }) {
        this.settingsHeading({ text: this.tr('帮助', 'Help') })
        Column() {
          if (!this.wide) {
            this.settingsRow({ title: this.tr('诊断信息', 'Diagnostics'), icon: $r('sys.symbol.stethoscope'), active: !this.busy,
              action: () => { this.openSettingsGroup('diag'); } })
            this.settingsDivider()
          }
          this.settingsRow({ title: this.tr('数据使用说明', 'How XDial Uses Data'), glyph: this.wide ? undefined : '☞',
            hideChevron: !this.wide, active: true, action: () => { this.pane = Pane.Privacy; } })
          this.settingsDivider()
          if (!this.wide) {
            this.settingsRow({ title: this.tr('隐私政策', 'Privacy Policy'), glyph: '▤', hideChevron: true, active: true,
              action: () => { this.privacy(); } })
            this.settingsDivider()
          }
          Row({ space: 8 }) {
            if (!this.wide) { this.settingsGlyph('◎') }
            Text(this.tr('语言', 'Language')).fontColor($r('app.color.ink')).layoutWeight(1)
            Text(this.lang === 'en' ? 'English' : '简体中文').fontColor($r('app.color.ink_secondary'))
            Text('›').fontSize(20).fontColor($r('app.color.ink_secondary'))
          }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
            .accessibilityGroup(true).accessibilityText(this.tr('语言', 'Language'))
            .bindMenu([
              { value: '简体中文', action: () => { this.setLanguage('zh'); } } as MenuElement,
              { value: 'English', action: () => { this.setLanguage('en'); } } as MenuElement
            ])
          this.settingsDivider()
          Row({ space: 8 }) {
            if (!this.wide) { this.settingsGlyph('ⓘ') }
            Text(this.tr('版本', 'Version')).fontColor($r('app.color.ink')).layoutWeight(1)
            Text(this.version).fontColor($r('app.color.ink_secondary'))
          }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
        }.backgroundColor($r('app.color.surface')).borderRadius(this.wide ? 16 : 22)
      }.alignItems(HorizontalAlign.Start).width('100%')
      if (!this.wide) { this.resetSettingsSection() }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  resetSettingsSection() {
    Column({ space: 8 }) {
      Column() {
        this.dangerRow({ title: this.saved.scenarios.length ? this.tr('恢复默认配置', 'Restore Default Configuration') : this.tr('使用直连配置', 'Use Direct'), glyph: this.wide ? undefined : '↶', active: !this.busy && this.session.canStart, action: () => { this.replace('reset'); } })
      }.backgroundColor($r('app.color.surface')).borderRadius(this.wide ? 16 : 22)
      this.footnote({ text: this.tr('恢复默认会清空线路、规则和场景，回到直连。连接期间不可用。', 'Restoring clears lines, rules and scenarios and returns to Direct. Unavailable while connected.') })
    }.alignItems(HorizontalAlign.Start).width('100%')
  }

  @Builder
  detail() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.notice) {
          Text(this.local(this.notice)).fontSize(15).fontColor($r('app.color.warning'))
        }
        if (this.pane === Pane.General || this.pane === Pane.Resources) {
          this.settingsContent()
        } else if (this.pane === Pane.Location) {
          LocationPage({ choices: this.saved.scenarios, places: $places, locationEnabled: $locationEnabled,
            changed: this.locationChanged })
        } else if (this.pane === Pane.Account) {
          AccountEditor({ item: this.account, idle: this.session.canStart, busy: $busy, done: async () => {
            await this.reload();
            this.back();
          } })
        } else if (this.pane === Pane.Diagnostics) {
          DiagnosticPage({ probe: this.probe, session: this.session, network: this.network })
        } else {
          Column({ space: 20 }) {
            Text(dataUseIntro(this.lang === 'en')).fontColor($r('app.color.ink'))
            ForEach(dataUseSections(this.lang === 'en'), (section: NoticeSection) => {
              Column({ space: 8 }) {
                Text(section.title).fontWeight(FontWeight.Bold)
                ForEach(section.points, (point: string) => {
                  Text(point).fontSize(14).fontColor($r('app.color.ink_secondary'))
                }, (point: string) => point)
              }.alignItems(HorizontalAlign.Start).width('100%')
            }, (section: NoticeSection) => section.title)
          }.alignItems(HorizontalAlign.Start).width('100%').padding(20).backgroundColor($r('app.color.surface')).borderRadius(22)
        }
      }.width('100%').constraintSize({ maxWidth: 620 })
      .padding({ left: this.wide ? 20 : 16, right: this.wide ? 20 : 16, top: 16, bottom: 28 })
    }.width('100%').height('100%').align(Alignment.Top)
  }

  @Builder
  header() {
    Row() {
      if (this.pane === Pane.Account) {
        Text(this.tr('VPN 账号', 'VPN Account')).fontSize(18).fontWeight(FontWeight.Bold).layoutWeight(1).fontColor($r('app.color.ink'))
        Button(this.tr('取消', 'Cancel')).height(44).backgroundColor($r('app.color.surface')).fontColor($r('app.color.accent'))
          .enabled(!this.busy).onClick(this.back)
      } else {
        Button({ type: ButtonType.Normal }) {
          Row({ space: 4 }) {
            if (this.pane !== Pane.General) {
              SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(16).fontColor([$r('app.color.accent')])
            }
            Text(this.pane === Pane.General ? this.tr('完成', 'Done') : this.tr('设置', 'Settings')).fontSize(15).fontColor($r('app.color.accent'))
          }
        }.width(84).height(44).padding(0).backgroundColor(Color.Transparent).enabled(!this.busy).onClick(this.back)
        Text(this.local(this.pane)).fontWeight(FontWeight.Bold)
          .fontSize(18).fontColor($r('app.color.ink')).textAlign(TextAlign.Center).layoutWeight(1)
        Row() {
          if (this.pane === Pane.Diagnostics) {
            Button({ type: ButtonType.Circle }) {
              Shape() {
                Path().commands('M8 8H5v13h14V8h-3 M12 15V3 M7.5 7.5 12 3l4.5 4.5')
                  .fill(Color.Transparent).stroke($r('app.color.accent')).strokeWidth('1.6px')
                  .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round)
              }.width(23).height(23).viewPort({ width: '24px', height: '24px' }).accessibilityLevel('no')
            }.width(44).height(44).backgroundColor(Color.Transparent)
            .accessibilityText(this.tr('分享诊断', 'Share diagnostics')).onClick(() => this.shareDiagnostics())
          }
        }.width(84).justifyContent(FlexAlign.End)
      }
    }.width('100%').padding({ left: 16, right: 16, top: 8 })
  }

  @Builder
  settingsCategory(group: string, glyph: string, zh: string, en: string) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        if (group === 'lines' || group === 'diag') {
          this.settingsIcon(group === 'diag' ? $r('sys.symbol.stethoscope') : $r('sys.symbol.slider_horizontal_2'),
            this.isSettingsGroupSelected(group) ? $r('app.color.surface') : $r('app.color.accent'))
        } else {
          Text(glyph).width(24).textAlign(TextAlign.Center).fontSize(20).accessibilityLevel('no')
        }
        Text(this.tr(zh, en)).layoutWeight(1).fontSize(16)
        if (!this.wide) {
          Text('›').fontSize(20).fontColor($r('app.color.ink_secondary')).accessibilityLevel('no')
        }
      }.width('100%').constraintSize({ minHeight: this.wide && this.shortSettings ? 40 : 48 }).padding({ left: 12, right: 12 })
        .foregroundColor(this.isSettingsGroupSelected(group) ? $r('app.color.surface') : $r('app.color.ink'))
    }.width('100%').padding(0).borderRadius(8)
      .backgroundColor(this.isSettingsGroupSelected(group) ? $r('app.color.accent') : Color.Transparent)
      .accessibilityText(this.tr(zh, en))
      .accessibilityDescription(this.isSettingsGroupSelected(group) ? this.tr('已选择', 'Selected') : '')
      .enabled(!this.busy).onClick(() => { this.openSettingsGroup(group); })
  }
  @Builder
  settingsGroups() {
    Column({ space: this.wide ? 2 : 8 }) {
      if (!this.wide || !this.shortSettings) {
        Text(this.tr('设置', 'Settings')).fontSize(15).fontColor($r('app.color.ink_secondary'))
          .padding({ left: 12, bottom: 4 })
      }
      Column({ space: this.wide ? 2 : 0 }) {
        this.settingsCategory('general', '⚙', '通用', 'General')
        this.settingsCategory('location', '⌖', '地点场景', 'Location Scenarios')
        this.settingsCategory('diag', 'ⓘ', '诊断信息', 'Diagnostics')
      }.width('100%').borderRadius(16)
        .backgroundColor(this.wide ? Color.Transparent : $r('app.color.surface'))
      Column() {
        this.settingsCategory('lines', '☷', '线路与规则', 'Lines & Rules')
      }.width('100%').padding({ top: this.shortSettings ? 6 : 12 })
    }.width('100%').alignItems(HorizontalAlign.Start)
      .padding(this.wide ? (this.shortSettings ? 8 : 14) : 20)
  }


  @Builder
  resourceSheet() {
    Resources({ saved: this.saved, busy: $busy, notice: $notice, reload: this.reload, initialScene: this.sceneTarget,
      chooseScene: this.chooseScene,
      idle: this.session.canStart, resourceOpen: $resourceOpen, back: this.back })
  }

  build() {
    Row() {
      if (this.wide && this.pane !== Pane.Account) {
        Scroll() { this.settingsGroups() }
          .width('25%').constraintSize({ minWidth: 156, maxWidth: 235 }).height('100%')
          .align(Alignment.Top).backgroundColor($r('app.color.surface_muted'))
        Divider().vertical(true).color($r('app.color.hairline')).height('100%')
      }
      Column() {
        if (this.pane === Pane.Account || this.pane === Pane.Diagnostics ||
            this.pane === Pane.Location || this.pane === Pane.Privacy) {
          this.header()
        } else if (!this.wide) {
          Text(this.tr('设置', 'Settings')).fontSize(18).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
            .width('100%').textAlign(TextAlign.Center).padding({ top: 12, bottom: 4 })
        }
        Column() { this.detail() }.width('100%').layoutWeight(1)
      }.layoutWeight(1).height('100%')
    }.width('100%').height('100%').alignItems(VerticalAlign.Top)
    .bindSheet(this.pane === Pane.Resources, this.resourceSheet(), {
      height: '96%', preferType: SheetType.BOTTOM, backgroundColor: $r('app.color.canvas'),
      maskColor: '#66000000', showClose: false, dragBar: false,
      onWillDismiss: (action: DismissSheetAction) => {
        if (this.busy) return;
        if (this.resourceOpen) this.back();
        else { this.back(); action.dismiss(); }
      }
    })
  }
}
