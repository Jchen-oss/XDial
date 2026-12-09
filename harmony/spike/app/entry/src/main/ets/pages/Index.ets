import { common } from '@kit.AbilityKit';
import { vpnExtension } from '@kit.NetworkKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { systemShare } from '@kit.ShareKit';
import { util } from '@kit.ArkTS';
import { atomicWrite, ProfileView, RoutingChoice, ScenarioChoice, VPNLine, profileAction, readProfile, saveProfile } from '../common/ProfileStore';
import { clearStatus } from '../common/CoreBridge';

import { beginRequest, endRequest, requested, sessionState, stopRequest, vpnWant } from '../common/VpnRecovery';

class ResourceChoice extends ScenarioChoice { enabled: boolean = false; }
class OfflineRule extends ScenarioChoice { cache_key: string = ''; state: string = ''; }
class SceneBinding { rule_id: string = ''; line_id: string = ''; partial: number = 0; }
class SceneDetail extends ScenarioChoice { line_id: string = ''; bindings: SceneBinding[] = []; source_order: boolean = false; }
class SceneView {
  lines: ResourceChoice[] = [];
  rules: ResourceChoice[] = [];
  scenario: SceneDetail = new SceneDetail();
}

@Entry
@Component
struct Index {
  private ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
  @State choices: RoutingChoice[] = [];
  @State lineLabels: ScenarioChoice[] = [];
  @State selected: string = '';
  @State busy: boolean = false;
  @State phase: string = '读取中';
  @State notice: string = '';
  @State nameAction: string = '';
  @State draftName: string = '';
  @State sceneView: SceneView | undefined = undefined;
  @State offlineRules: OfflineRule[] = [];
  @State accounts: ScenarioChoice[] = [];
  @State accountID: string = '';
  @State username: string = '';
  @State password: string = '';
  @State settings: boolean = false;
  @State connectOnOpen: boolean = false;
  @State diagnostics: boolean = false;
  @State commandPending: boolean = false;
  @State settingsGroup: string = '通用';
  @State wide: boolean = false;
  @State scenesExpanded: boolean = false;
  @State dialSize: number = 198;
  private lastDialTap: number = 0;
  private timer: number = -1;
  private generation: number = 0;
  // Geometry shared with the Apple DialLayout, in its 13.2-unit disc.
  private holeStep: number = 2 * Math.asin(3.39 / 9.3) * 180 / Math.PI;
  private lastHole: number = 47.5 + Math.asin((3.39 - 1.1 + 0.6) / 4.65) * 180 / Math.PI;
  private holes: number[] = [5, 4, 3, 2, 1, 0].map((i: number) => this.lastHole + i * this.holeStep);


  onPageShow(): void {
    const dir = this.ctx.filesDir;
    this.connectOnOpen = fileIo.accessSync(dir + '/connect-on-open');
    if (!AppStorage.get<boolean>('launchPreferenceApplied')) {
      AppStorage.setOrCreate<boolean>('launchPreferenceApplied', true);
      if (this.connectOnOpen && !requested(dir)) {
        this.phase = '未连接';
        this.toggle();
      }
    }
    this.refreshChoices().catch(() => { this.notice = '无法读取已保存的配置'; });
    this.observe(++this.generation);
  }

  onPageHide(): void {
    this.generation++;
    clearTimeout(this.timer);
  }

  private async observe(generation: number): Promise<void> {
    const dir = this.ctx.filesDir;
    const token = requested(dir);
    try {
      const phase = await sessionState(dir, token);
      if (generation !== this.generation || requested(dir) !== token || this.commandPending) return;
      if (phase === '未连接' && this.phase === '正在连接') this.notice = '连接未建立，请检查配置和 VPN 授权';
      this.phase = phase;
      if (phase === '已连接') {
        const scene = dir + '/vpn-scene-' + token;
        if (fileIo.accessSync(scene)) this.selected = fileIo.readTextSync(scene);
      }
    } catch (e) {
      if (generation === this.generation) this.phase = '读取中';
    } finally {
      if (generation === this.generation) this.timer = setTimeout(() => this.observe(generation), 750);
    }
  }

  private async refreshChoices(): Promise<void> {
    const view = JSON.parse(await readProfile(this.ctx.filesDir)) as ProfileView;
    this.accounts = (view.lines || []).filter((line: VPNLine) => line.enabled && line.type === 'vpn')
      .map((line: VPNLine): ScenarioChoice => ({ id: line.id, name: line.name } as ScenarioChoice));
    this.lineLabels = (view.lines || []).map((line: VPNLine): ScenarioChoice => ({ id: line.id, name: line.name || line.type } as ScenarioChoice));
    this.choices = view.scenarios;
    this.selected = view.active_scenario_id;
    await this.refreshOfflineRules();
  }

  private async refreshOfflineRules(): Promise<void> {
    const dir = this.ctx.filesDir;
    const view = await profileAction('offline_rules', await readProfile(dir), dir + '/state');
    this.offlineRules = JSON.parse(view) as OfflineRule[];
  }

  private async importOfflineRule(rule: OfflineRule): Promise<void> {
    const dir = this.ctx.filesDir;
    if (this.busy || requested(dir)) return;
    this.busy = true;
    try {
      const files = await new picker.DocumentViewPicker(this.ctx).select({ maxSelectNumber: 1 });
      if (!files.length) return;
      const file = fileIo.openSync(files[0], fileIo.OpenMode.READ_ONLY);
      let data = '';
      try {
        const size = fileIo.statSync(file.fd).size;
        if (size < 1 || size > 1024 * 1024) throw new Error('invalid size');
        const bytes = new ArrayBuffer(size);
        if (fileIo.readSync(file.fd, bytes) !== size) throw new Error('incomplete read');
        data = new util.Base64Helper().encodeToStringSync(new Uint8Array(bytes));
      } finally { fileIo.closeSync(file); }
      const input = JSON.stringify({ base: dir + '/state', id: rule.id, key: rule.cache_key, data: data });
      await profileAction('offline_import', await readProfile(dir), input);
      await this.refreshOfflineRules();
      this.notice = '已校验并保存离线规则';
    } catch (e) { this.notice = '规则导入失败，请检查文件格式及大小（上限 1 MiB）'; }
    finally { this.busy = false; }
  }

  private async importProfile(): Promise<void> {
    const dir = this.ctx.filesDir;
    if (this.busy) return;
    if (requested(dir)) { this.log('请先断开 VPN 再导入 Profile'); return; }
    this.busy = true;
    try {
      const files = await new picker.DocumentViewPicker(this.ctx).select({ maxSelectNumber: 1 });
      if (!files.length) return;
      const file = fileIo.openSync(files[0], fileIo.OpenMode.READ_ONLY);
      let content = '';
      try {
        const size = fileIo.statSync(file.fd).size;
        if (!size || size > 4 * 1024 * 1024) throw new Error('请选择 4 MiB 以内的 Profile');
        const buf = new ArrayBuffer(size);
        if (fileIo.readSync(file.fd, buf) !== size) throw new Error('读取文件不完整');
        content = util.TextDecoder.create('utf-8').decodeWithStream(new Uint8Array(buf));
      } finally { fileIo.closeSync(file); }
      const profile = await profileAction('import', content, util.generateRandomUUID());
      await saveProfile(dir + '/profile.sealed', profile);
      await this.refreshChoices();
      this.log('已导入 Profile');
    } catch (e) { this.log('导入失败，请检查文件格式和场景配置'); }
    finally { this.busy = false; }
  }

  private setConnectOnOpen(enabled: boolean): void {
    const path = this.ctx.filesDir + '/connect-on-open';
    try {
      if (enabled) atomicWrite(path, '1');
      else if (fileIo.accessSync(path)) fileIo.unlinkSync(path);
      this.connectOnOpen = enabled;
    } catch (e) { this.notice = '无法保存连接设置'; }
  }

  private async exportProfile(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      const content = await profileAction('export', await readProfile(this.ctx.filesDir), '');
      const uris = await new picker.DocumentViewPicker(this.ctx).save({ newFileNames: ['XDial.json'] });
      if (!uris.length) return;
      const file = fileIo.openSync(uris[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        const bytes = new util.TextEncoder().encodeInto(content);
        let pos = 0;
        while (pos < bytes.length) {
          const count = fileIo.writeSync(file.fd, bytes.slice(pos).buffer);
          if (count <= 0) throw new Error('write failed');
          pos += count;
        }
        fileIo.fsyncSync(file.fd);
      } finally { fileIo.closeSync(file); }
      this.notice = '已导出配置';
    } catch (e) { this.notice = '导出失败，请检查文件位置'; }
    finally { this.busy = false; }
  }

  private chooseScene(item: RoutingChoice): void {
    if (this.busy || this.commandPending || this.selected === item.id) return;
    const token = requested(this.ctx.filesDir);
    if (!token) {
      this.selectScene(item.id);
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '切换到「' + this.sceneName(item) + '」？',
      message: '新场景准备好后接手，正在进行的下载或通话可能会短暂中断。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '切换', action: () => {
        if (!this.commandPending && requested(this.ctx.filesDir) === token) this.selectScene(item.id);
      } }
    });
  }

  private async selectScene(id: string): Promise<void> {
    if (this.busy || this.selected === id) return;
    this.busy = true;
    const dir = this.ctx.filesDir;
    try {
      const token = requested(dir);
      if (token && !fileIo.accessSync(dir + '/vpn-owner-' + token)) throw new Error('请等待 VPN 启动完成');
      const profile = await profileAction('select', await readProfile(dir), id);
      const path = token ? dir + '/candidate-' + token : dir + '/profile.sealed';
      if (token && fileIo.accessSync(path)) throw new Error('已有切换正在进行');
      await saveProfile(path, profile);
      if (token && requested(dir) !== token) {
        if (fileIo.accessSync(path)) fileIo.unlinkSync(path);
        throw new Error('连接已结束');
      }
      if (token) {
        this.log('正在切换场景');
        while (requested(dir) === token && fileIo.accessSync(path)) {
          await new Promise<void>((done) => { setTimeout(done, 250); });
        }
        this.notice = '';
      }
      await this.refreshChoices();
      if (this.selected !== id) this.notice = '切换失败，已保留原场景';
    } catch (e) {
      const reason = (e as Error).message;
      this.notice = /^当前鸿蒙版本不支持活动线路类型 [a-z0-9_-]+$/.test(reason) ? reason : '场景暂不可用，请检查配置或连接状态';
    }
    finally { this.busy = false; }
  }

  private async openAccount(id: string): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      const view = JSON.parse(await readProfile(this.ctx.filesDir)) as ProfileView;
      const line = view.lines.find((entry: VPNLine) => entry.id === id);
      if (!line) throw new Error('missing account');
      this.username = line.vpn_username || '';
      this.password = line.vpn_password || '';
      this.notice = '';
      this.accountID = id;
    } catch (e) { this.notice = '无法读取账号'; }
    finally { this.busy = false; }
  }

  private async saveAccount(): Promise<void> {
    const dir = this.ctx.filesDir;
    if (this.busy || this.commandPending || requested(dir) || !this.username.trim() || !this.password) return;
    this.busy = true;
    try {
      const input = JSON.stringify({ id: this.accountID, username: this.username.trim(), password: this.password });
      const next = await profileAction('vpn_account', await readProfile(dir), input);
      await saveProfile(dir + '/profile.sealed', next);
      this.closeAccount();
      this.notice = '账号已保存，可以连接 VPN';
    } catch (e) { this.notice = '账号保存失败'; }
    finally { this.busy = false; }
  }

  private closeAccount(): void {
    this.password = '';
    this.username = '';
    this.accountID = '';
  }

  private async showScene(id: string): Promise<void> {
    if (!id || this.busy) return;
    this.busy = true;
    try {
      const raw = await readProfile(this.ctx.filesDir);
      this.sceneView = JSON.parse(await profileAction('scene_view', raw, id)) as SceneView;
      this.nameAction = '';
      this.draftName = '';
      this.notice = '';
    } catch (e) { this.notice = '无法读取场景配置'; }
    finally { this.busy = false; }
  }

  private async editScene(action: string, rule: string = '', line: string = '', name: string = ''): Promise<void> {
    const dir = this.ctx.filesDir;
    if (!this.sceneView || this.busy || requested(dir) || this.commandPending) return;
    const id = this.sceneView.scenario.id;
    this.busy = true;
    try {
      const raw = await readProfile(dir);
      const cmd = JSON.stringify({ action: action, id: id, rule_id: rule, line_id: line, name: name });
      const next = await profileAction('scene_edit', raw, cmd);
      const view = JSON.parse(next) as ProfileView;
      const target = action === 'create' ? view.scenarios[view.scenarios.length - 1].id :
        (action === 'delete' ? view.active_scenario_id : id);
      const updated = JSON.parse(await profileAction('scene_view', next, target)) as SceneView;
      if (requested(dir)) throw new Error('session started');
      await saveProfile(dir + '/profile.sealed', next);
      this.sceneView = updated;
      this.nameAction = '';
      this.draftName = '';
      await this.refreshChoices();
      this.notice = '已保存';
    } catch (e) { this.notice = action === 'delete' ? '无法删除当前场景或仍有自动选择条件的场景' : '未能保存场景，请检查名称和出口'; }
    finally { this.busy = false; }
  }

  private nameFor(items: ResourceChoice[], id: string): string {
    const item = items.find((entry: ResourceChoice) => entry.id === id);
    return (item?.name || id) + (item && !item.enabled ? '（已停用）' : '');
  }

  @Builder
  exitRow(title: string, line: string, rule: string) {
    Row({ space: 8 }) {
      Text(title).layoutWeight(1)
      Button(this.nameFor(this.sceneView?.lines || [], line)).type(ButtonType.Capsule)
        .enabled(!this.busy && !this.commandPending && this.phase === '未连接')
        .bindMenu((this.sceneView?.lines || []).filter((item: ResourceChoice) => item.enabled)
          .map((item: ResourceChoice): MenuElement => ({ value: item.name || item.id,
            action: () => { this.editScene(rule ? 'bind' : 'default', rule, item.id); } } as MenuElement)))
    }.width('100%').constraintSize({ minHeight: 54 })
  }

  onBackPress(): boolean {
    if (this.accountID) { if (!this.busy) this.closeAccount(); return true; }
    if (this.busy && this.sceneView) return true;
    if (this.sceneView) { this.sceneView = undefined; this.notice = ''; return true; }
    if (this.diagnostics) { this.diagnostics = false; return true; }
    if (this.settings) { this.settings = false; return true; }
    return false;
  }

  private log(line: string): void { this.notice = line; }

  private async toggle(): Promise<void> {
    if (this.commandPending || this.phase === '读取中') return;
    const dir = this.ctx.filesDir;
    const active = requested(dir);
    if (!active && (this.busy || this.phase !== '未连接')) return;
    if (active && this.phase === '未连接') return;
    // Two taps on the same dial should issue only the first command.
    const now = Date.now();
    const elapsed = now - this.lastDialTap;
    if (elapsed >= 0 && elapsed < 500) return;
    this.lastDialTap = now;
    this.commandPending = true;
    this.notice = '';
    try {
      if (active) {
        this.phase = '正在断开';
        await stopRequest(dir, this.ctx.applicationInfo.name, active);
      } else {
        const token = beginRequest(dir);
        this.phase = '正在连接';
        try {
          clearStatus(dir);
          await vpnExtension.startVpnExtensionAbility(vpnWant(this.ctx.applicationInfo.name, token));
        } catch (e) {
          endRequest(dir, token);
          throw e as Error;
        }
      }
    } catch (e) { this.notice = active ? '无法断开 VPN，请重试' : '连接失败，请检查系统 VPN 授权'; }
    finally { this.commandPending = false; }
  }

  private sceneName(item: ScenarioChoice): string {
    if (item.name) return item.name;
    return item.id === 's' && !fileIo.accessSync(this.ctx.filesDir + '/profile.sealed') ? '直连' : item.id;
  }

  private sceneGlyph(item: RoutingChoice): string {
    switch (item.icon) {
      case 'office': return '▦';
      case 'travel': return '✈';
      case 'harbor': case 'hongkong': return '⚓';
      default: return '◎';
    }
  }

  private routingSummary(item: RoutingChoice): string {
    const line = this.lineLabels.find((entry: ScenarioChoice) => entry.id === item.default_line_id);
    const target = line?.name || item.default_subscription_id || '';
    if (!target) return '还没有设置出口';
    const count = item.bindings?.length || 0;
    return count ? count.toString() + ' 条分流规则，其余走' + target : '全部流量走' + target;
  }

  private currentSceneName(): string {
    const item = this.choices.find((choice: ScenarioChoice) => choice.id === this.selected);
    return item ? this.sceneName(item) : '';
  }

  @Builder
  dial() {
    Stack() {
      ForEach(this.holes, (angle: number) => {
        Circle({ width: this.dialSize / 6, height: this.dialSize / 6 }).fill($r('app.color.dial_ink'))
          .translate({ x: this.dialSize * 4.65 / 13.2 * Math.cos(angle * Math.PI / 180),
            y: this.dialSize * 4.65 / 13.2 * Math.sin(angle * Math.PI / 180) })
      })
      Rect({ width: this.dialSize * 2.82 / 13.2, height: this.dialSize / 11, radius: this.dialSize / 22 })
        .fill($r('app.color.dial_ink')).rotate({ angle: 47.5 })
        .translate({ x: this.dialSize * 0.248, y: this.dialSize * 0.270 })
      Text(this.phase === '读取中' ? '…' : '⏻').fontSize(this.dialSize * 0.15).fontWeight(FontWeight.Bold)
        .fontColor(this.phase === '已连接' ? $r('app.color.success') : $r('app.color.dial_ink'))
        .width(this.dialSize * 4.8 / 13.2).height(this.dialSize * 4.8 / 13.2).textAlign(TextAlign.Center)
        .borderRadius(this.dialSize / 2).backgroundColor($r('app.color.surface_muted'))
    }.width(this.dialSize).height(this.dialSize).borderRadius(this.dialSize / 2).backgroundColor($r('app.color.dial_face'))
      .border({ width: 2, color: this.phase === '已连接' ? $r('app.color.success') : $r('app.color.hairline') })
      .accessibilityText(this.phase === '未连接' ? '连接 VPN' : '断开 VPN')
      .enabled(!this.commandPending && this.phase !== '读取中' && (!this.busy || this.phase !== '未连接'))
      .onClick(() => { this.toggle(); })
  }

  @Builder
  settingsRow(title: string, active: boolean, action: () => void) {
    Row({ space: 8 }) {
      Text(title).fontColor($r('app.color.ink')).layoutWeight(1)
      Text('›').fontSize(20).fontColor($r('app.color.ink_secondary'))
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .backgroundColor($r('app.color.surface')).borderRadius(12).enabled(active).opacity(active ? 1 : 0.5)
      .accessibilityGroup(true).accessibilityText(title).onClick(action)
  }

  @Builder
  settingsContent() {
    Column({ space: 18 }) {
      if (!this.wide && this.accounts.length) {
        Column({ space: 8 }) {
          Text('账号').fontWeight(FontWeight.Bold)
          ForEach(this.accounts, (item: ScenarioChoice) => {
            this.settingsRow(item.name || 'VPN 账号', !this.busy && !this.commandPending, () => { this.openAccount(item.id); })
          }, (item: ScenarioChoice) => item.id)
        }.alignItems(HorizontalAlign.Start).width('100%')
      }
      if (!this.wide || this.settingsGroup === '通用') {
        Column({ space: 8 }) {
          Text('通用').fontWeight(FontWeight.Bold)
          Row() {
            Text('打开 XDial 后自动连接').layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.connectOnOpen }).accessibilityText('打开 XDial 后自动连接')
              .onChange((on: boolean) => this.setConnectOnOpen(on))
          }.width('100%').padding(16).backgroundColor($r('app.color.surface')).borderRadius(16)
        }.alignItems(HorizontalAlign.Start).width('100%')
      }
      if (!this.wide || this.settingsGroup === '配置') {
        Column({ space: 8 }) {
          Text('配置').fontWeight(FontWeight.Bold)
          Column() {
            this.settingsRow('查看与编辑场景出口', !this.busy && !!this.selected, () => { this.showScene(this.selected); })
            Divider()
            this.settingsRow('导入本地配置', !this.busy && this.phase === '未连接', () => { this.importProfile(); })
            Divider()
            this.settingsRow('导出配置', !this.busy, () => { this.exportProfile(); })
          }.backgroundColor($r('app.color.surface')).borderRadius(16)
        }.alignItems(HorizontalAlign.Start).width('100%')
        if (this.offlineRules.length) {
          Column({ space: 8 }) {
            Text('离线规则').fontWeight(FontWeight.Bold)
            Column() {
              ForEach(this.offlineRules, (rule: OfflineRule, index: number) => {
                if (index) { Divider() }
                this.settingsRow(rule.name + ' · ' + (rule.state === 'valid' ? '已缓存' : (rule.state === 'stale' ? '更新缓存' : '导入文件')),
                  !this.busy && this.phase === '未连接', () => { this.importOfflineRule(rule); })
              }, (rule: OfflineRule) => rule.cache_key + rule.state)
            }.backgroundColor($r('app.color.surface')).borderRadius(16)
          }.alignItems(HorizontalAlign.Start).width('100%')
        }
      }
      if (!this.wide || this.settingsGroup === '诊断') {
        Column({ space: 8 }) {
          Text('诊断').fontWeight(FontWeight.Bold)
          this.settingsRow('会话诊断', true, () => { this.diagnostics = true; })
        }.alignItems(HorizontalAlign.Start).width('100%')
      }
      if (this.notice) { Text(this.notice).width('100%') }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  private diagnosticReport(): string {
    return ['XDial · HarmonyOS', 'VPN 状态  ' + this.phase, '可用场景  ' + this.choices.length.toString()].join('\n');
  }

  private async shareDiagnostics(): Promise<void> {
    try {
      const data = new systemShare.SharedData({ utd: 'general.plain-text', content: this.diagnosticReport(), title: 'XDial Diagnostics' });
      await new systemShare.ShareController(data).show(this.ctx, {});
    } catch (e) { this.notice = '无法打开分享面板'; }
  }

  @Builder
  settingsDetail() {
    if (this.sceneView) {
      Column({ space: 12 }) {
        Text('基本信息').fontWeight(FontWeight.Bold)
        Button(this.sceneView.scenario.name || this.sceneView.scenario.id).enabled(!this.busy)
          .bindMenu(this.choices.map((item: ScenarioChoice): MenuElement => ({ value: this.sceneName(item),
            action: () => { this.showScene(item.id); } } as MenuElement)))
        if (this.phase === '未连接') {
          if (this.nameAction) {
            TextInput({ placeholder: '场景名称', text: this.draftName }).maxLength(80)
              .onChange((name: string) => { this.draftName = name; })
            Row({ space: 8 }) {
              Button('取消').enabled(!this.busy).onClick(() => { this.nameAction = ''; this.draftName = ''; })
              Button(this.nameAction === 'create' ? '创建场景' : '保存名称').enabled(!this.busy && !!this.draftName.trim())
                .onClick(() => { this.editScene(this.nameAction, '', this.nameAction === 'create' ? 'direct' : '', this.draftName); })
            }
            if (this.nameAction === 'create') { Text('新场景默认直连，可在创建后修改出口。').fontSize(14) }
          } else {
            Row({ space: 8 }) {
              Button('新建场景').onClick(() => { this.draftName = ''; this.nameAction = 'create'; })
              Button('修改名称').onClick(() => { this.draftName = this.sceneView?.scenario.name || ''; this.nameAction = 'rename'; })
            }.enabled(!this.busy)
          }
        }
        this.exitRow('默认出口', this.sceneView.scenario.line_id, '')
        Divider()
        Text('规则集出口').fontWeight(FontWeight.Bold)
        if (this.sceneView.scenario.source_order) { Text('匹配顺序沿用导入配置').fontSize(14) }
        if (!this.sceneView.scenario.bindings.length) { Text('暂无规则绑定').fontColor($r('app.color.ink_secondary')) }
        ForEach(this.sceneView.scenario.bindings, (binding: SceneBinding) => {
          this.exitRow(this.nameFor(this.sceneView?.rules || [], binding.rule_id) +
            (binding.partial ? '（部分条件）' : ''), binding.line_id, binding.rule_id)
        }, (binding: SceneBinding) => JSON.stringify(binding))
        if (this.phase === '未连接' && !this.nameAction) {
          Button('删除此场景').enabled(!this.busy && this.sceneView.scenario.id !== this.selected)
            .onClick(() => {
              this.getUIContext().showAlertDialog({ title: '删除此场景？', message: '保留该场景引用的线路和规则。',
                primaryButton: { value: '取消', action: () => {} },
                secondaryButton: { value: '删除', action: () => { this.editScene('delete'); } } });
            })
        }
        if (this.phase !== '未连接') { Text('断开连接后才能修改出口。').fontSize(14) }
        if (this.notice) { Text(this.notice) }
      }.alignItems(HorizontalAlign.Start).width('100%').padding(20).backgroundColor($r('app.color.surface')).borderRadius(22)
    } else if (this.diagnostics) {
      Column({ space: 16 }) {
        Text(this.diagnosticReport()).fontFamily('monospace').copyOption(CopyOptions.InApp)
        if (this.notice) { Text(this.notice) }
      }.alignItems(HorizontalAlign.Start).width('100%').padding(20).backgroundColor($r('app.color.surface')).borderRadius(22)
    } else { this.settingsContent() }
  }

  build() {
    Scroll() {
      Column({ space: 20 }) {
        Row() {
          if (this.accountID || this.settings) {
            if (!this.accountID || !this.wide) {
            Button(this.accountID ? '取消' : '返回').type(ButtonType.Normal).borderRadius(16)
              .backgroundColor($r('app.color.surface')).fontColor($r('app.color.accent'))
              .enabled(!this.busy).onClick(() => { this.onBackPress(); })
            }
            Text(this.accountID ? '账号' : this.sceneView ? '场景出口' : this.diagnostics ? '诊断信息' : '设置')
              .fontSize(this.wide ? 22 : 18).fontWeight(FontWeight.Bold).layoutWeight(1)
              .textAlign(this.wide ? TextAlign.Start : TextAlign.Center)
            if (this.diagnostics && !this.accountID) {
              Button('分享诊断').backgroundColor($r('app.color.surface')).fontColor($r('app.color.accent'))
                .onClick(() => { this.shareDiagnostics(); })
            } else if (!this.wide) { Blank().width(72) }
          } else {
            Text('XDial').fontSize(22).fontWeight(FontWeight.Bold).layoutWeight(1)
            Button('⚙').type(ButtonType.Circle).width(44).height(44).accessibilityText('设置')
              .backgroundColor($r('app.color.surface')).fontColor($r('app.color.accent'))
              .enabled(!this.busy).onClick(() => { this.settings = true; })
          }
        }.width('100%')
        if (this.accountID) {
          Column({ space: 14 }) {
            Text(this.accounts.find((item: ScenarioChoice) => item.id === this.accountID)?.name || 'VPN 账号').fontSize(20).fontWeight(FontWeight.Bold)
            if (this.phase !== '未连接') { Text('断开连接后才能修改账号。').fontSize(14) }
            Text('用户名').fontWeight(FontWeight.Medium)
            TextInput({ placeholder: '用户名', text: this.username }).enabled(this.phase === '未连接' && !this.busy).onChange((v: string) => { this.username = v; })
            Text('密码').fontWeight(FontWeight.Medium)
            TextInput({ placeholder: '密码', text: this.password }).type(InputType.Password).enabled(this.phase === '未连接' && !this.busy)
              .onChange((v: string) => { this.password = v; })
            Text('账号和密码仅保存在此设备上。').fontSize(13).fontColor($r('app.color.ink_secondary'))
            Row({ space: 12 }) {
              if (this.wide) {
                Blank()
                Button('取消').enabled(!this.busy).onClick(() => { this.closeAccount(); })
              }
              Button('保存账号').width(this.wide ? 120 : '100%').enabled(!this.busy && !!this.username.trim() && !!this.password && this.phase === '未连接')
                .onClick(() => { this.saveAccount(); })
            }.width('100%')
            if (this.notice) { Text(this.notice) }
          }.alignItems(HorizontalAlign.Start).width('100%').padding(20).backgroundColor($r('app.color.surface')).borderRadius(22)
        } else if (this.settings) {
          if (this.wide) {
            Row({ space: 20 }) {
              Column({ space: 8 }) {
                ForEach(['通用', '配置', '诊断'], (group: string) => {
                  Button(group).width('100%').borderRadius(8)
                    .backgroundColor(this.settingsGroup === group ? $r('app.color.accent') : $r('app.color.surface'))
                    .fontColor(this.settingsGroup === group ? $r('app.color.surface') : $r('app.color.ink'))
                    .enabled(!this.busy).onClick(() => { this.sceneView = undefined; this.diagnostics = false; this.notice = ''; this.settingsGroup = group; })
                })
              }.width(180)
              Column() { this.settingsDetail() }.layoutWeight(1)
            }.alignItems(VerticalAlign.Top).width('100%')
          } else { this.settingsDetail() }
        } else {
          if (this.wide) {
            Row({ space: 10 }) {
              Column({ space: 6 }) {
                Text(this.phase).fontSize(24).fontWeight(FontWeight.Bold)
                Text(this.currentSceneName()).fontSize(15)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              this.dial()
            }.width('100%')
          } else {
            Column({ space: 18 }) {
              this.dial()
              Text(this.phase).fontSize(30).fontWeight(FontWeight.Bold)
            }.padding({ top: 26, bottom: 14 }).width('100%')
          }
          Column({ space: this.wide ? 6 : 10 }) {
            if (this.wide) {
              Button(this.scenesExpanded ? '收起场景' : '选择场景').onClick(() => { this.scenesExpanded = !this.scenesExpanded; })
            } else {
              Text('上网方式').fontSize(15).fontWeight(FontWeight.Bold)
            }
            if (!this.wide || this.scenesExpanded) {
              ForEach(this.choices, (item: RoutingChoice) => {
                Row({ space: 14 }) {
                  Text(this.sceneGlyph(item)).width(this.wide ? 32 : 44).height(this.wide ? 32 : 44)
                    .textAlign(TextAlign.Center).fontSize(18).borderRadius(13)
                    .fontColor(this.selected === item.id ? $r('app.color.surface') : $r('app.color.accent'))
                    .backgroundColor(this.selected === item.id ? $r('app.color.accent') : $r('app.color.surface_muted'))
                  Column({ space: 3 }) {
                    Text(this.sceneName(item)).fontWeight(FontWeight.Bold)
                    Text(this.routingSummary(item)).fontSize(14).fontColor($r('app.color.ink_secondary'))
                  }.alignItems(HorizontalAlign.Start).layoutWeight(1)
                  Radio({ value: item.id, group: 'scenario' }).checked(this.selected === item.id).hitTestBehavior(HitTestMode.None)
                }.width('100%').padding(this.wide ? 9 : 16).backgroundColor($r('app.color.surface')).borderRadius(22)
                  .border({ width: this.selected === item.id ? 1.5 : 0, color: $r('app.color.accent') })
                  .enabled(!this.busy && !this.commandPending).onClick(() => { this.chooseScene(item); })
              }, (item: ScenarioChoice) => item.id)
            }
          }.width('100%').alignItems(HorizontalAlign.Start)
          if (this.accounts.length) {
            Column({ space: 10 }) {
              Text('账号').fontSize(15).fontWeight(FontWeight.Bold)
              ForEach(this.accounts, (item: ScenarioChoice) => {
                Button((item.name || 'VPN') + ' · 账号').width('100%').height(52)
                  .backgroundColor($r('app.color.surface')).fontColor($r('app.color.ink')).borderRadius(16)
                  .enabled(!this.busy && !this.commandPending)
                  .onClick(() => { this.openAccount(item.id); })
              }, (item: ScenarioChoice) => item.id)
            }.width('100%').alignItems(HorizontalAlign.Start)
          }
          if (this.notice) { Text(this.notice).width('100%').fontSize(14) }
        }
      }.width('100%').constraintSize({ maxWidth: this.wide ? (this.settings || this.diagnostics || this.sceneView ? 810 : 360) : 560 }).padding({ left: 20, right: 20, top: 24, bottom: 28 })
    }.width('100%').height('100%').align(Alignment.Top).backgroundColor($r('app.color.canvas'))
      .onAreaChange((_old: Area, area: Area) => {
        const width = parseFloat(area.width.toString());
        const height = parseFloat(area.height.toString());
        if (width > 0) this.wide = width >= 700;
        if (height > 0) this.dialSize = this.wide ? 112 : Math.min(216, Math.max(160, height * 0.26));
      })
  }
}
