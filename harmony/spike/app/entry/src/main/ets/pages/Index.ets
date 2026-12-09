import { common } from '@kit.AbilityKit';
import { vpnExtension } from '@kit.NetworkKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { atomicWrite, ProfileView, ScenarioChoice, VPNLine, profileAction, readProfile, saveProfile } from '../common/ProfileStore';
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
  @State choices: ScenarioChoice[] = [];
  @State selected: string = '';
  @State busy: boolean = false;
  @State phase: string = '读取中';
  @State notice: string = '';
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
  @State viewportHeight: number = 760;
  @State scenesExpanded: boolean = false;
  private get dialSize(): number {
    return this.wide ? 112 : Math.min(216, Math.max(160, this.viewportHeight * 0.26));
  }
  private lastDialTap: number = 0;
  private timer: number = -1;
  private generation: number = 0;
  private holes: number[] = [302, 259, 216, 173, 130, 87];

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
      this.notice = '';
    } catch (e) { this.notice = '无法读取场景配置'; }
    finally { this.busy = false; }
  }

  private async editExit(rule: string, line: string): Promise<void> {
    const dir = this.ctx.filesDir;
    if (!this.sceneView || this.busy || requested(dir) || this.commandPending) return;
    const id = this.sceneView.scenario.id;
    this.busy = true;
    try {
      const raw = await readProfile(dir);
      const cmd = JSON.stringify({ action: rule ? 'bind' : 'default', id: id, rule_id: rule, line_id: line });
      const next = await profileAction('scene_edit', raw, cmd);
      const updated = JSON.parse(await profileAction('scene_view', next, id)) as SceneView;
      if (requested(dir)) throw new Error('session started');
      await saveProfile(dir + '/profile.sealed', next);
      this.sceneView = updated;
      this.notice = '已保存';
    } catch (e) { this.notice = '未能保存出口设置'; }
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
            action: () => { this.editExit(rule, item.id); } } as MenuElement)))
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

  private currentSceneName(): string {
    const item = this.choices.find((choice: ScenarioChoice) => choice.id === this.selected);
    return item ? this.sceneName(item) : '';
  }

  @Builder
  dial() {
            Stack() {
              ForEach(this.holes, (angle: number) => {
                Circle({ width: this.dialSize * 0.14, height: this.dialSize * 0.14 }).fill($r('app.color.canvas'))
                  .translate({ x: this.dialSize * 0.34 * Math.cos(angle * Math.PI / 180), y: this.dialSize * 0.34 * Math.sin(angle * Math.PI / 180) })
              })
              Rect({ width: this.dialSize * 0.18, height: this.dialSize * 0.05, radius: 4 }).fill($r('app.color.accent'))
                .rotate({ angle: 47 }).translate({ x: this.dialSize * 0.24, y: this.dialSize * 0.26 })
              Text(this.phase === '读取中' ? '…' : '⏻').fontSize(this.dialSize * 0.18).fontWeight(FontWeight.Bold)
            }.width(this.dialSize).height(this.dialSize).borderRadius(this.dialSize / 2).backgroundColor($r('app.color.surface'))
              .border({ width: 2, color: this.phase === '已连接' ? $r('app.color.success') : $r('app.color.accent') })
              .accessibilityText(this.phase === '未连接' ? '连接 VPN' : '断开 VPN')
              .enabled(!this.commandPending && this.phase !== '读取中' && (!this.busy || this.phase !== '未连接'))
              .onClick(() => { this.toggle(); })
  }

  @Builder
  settingsContent() {
          Column({ space: 14 }) {
            if (!this.wide || this.settingsGroup === '通用') {
            Row() {
              Text('打开 XDial 后自动连接').layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.connectOnOpen })
                .accessibilityText('打开 XDial 后自动连接').onChange((on: boolean) => this.setConnectOnOpen(on))
            }.width('100%')
            }
            if (!this.wide || this.settingsGroup === '配置') {
            Button('查看与编辑场景出口').width('100%').enabled(!this.busy && !!this.selected)
              .onClick(() => { this.showScene(this.selected); })
            Button('导入本地配置').width('100%').enabled(!this.busy && this.phase === '未连接')
              .onClick(() => { this.importProfile(); })
            Button('导出配置').width('100%').enabled(!this.busy).onClick(() => { this.exportProfile(); })
            if (this.offlineRules.length > 0) {
              Text('离线规则').width('100%').fontSize(18).fontWeight(FontWeight.Bold)
              ForEach(this.offlineRules, (rule: OfflineRule) => {
                Button(rule.name + ' · ' + (rule.state === 'valid' ? '已缓存' : (rule.state === 'stale' ? '更新缓存' : '导入文件')))
                  .width('100%').enabled(!this.busy && this.phase === '未连接').onClick(() => { this.importOfflineRule(rule); })
              }, (rule: OfflineRule) => rule.cache_key + rule.state)
            }
            }
            if (!this.wide || this.settingsGroup === '诊断') {
            Button('会话诊断').width('100%').onClick(() => { this.diagnostics = true; })
            }
            if (this.notice) { Text(this.notice).width('100%') }
          }.width('100%').padding(20).backgroundColor($r('app.color.surface')).borderRadius(22)
  }

  build() {
    Scroll() {
      Column({ space: 20 }) {
        Row() {
          Text(this.accountID ? '账号' : this.sceneView ? '场景出口' : this.diagnostics ? '会话诊断' : this.settings ? '设置' : 'XDial').fontSize(22).fontWeight(FontWeight.Bold).layoutWeight(1)
          Button(this.accountID || this.sceneView || this.diagnostics || this.settings ? '返回' : '⚙').type(ButtonType.Capsule)
            .accessibilityText(this.accountID || this.sceneView || this.diagnostics || this.settings ? '返回' : '设置')
            .backgroundColor($r('app.color.surface')).fontColor($r('app.color.ink'))
            .enabled(!this.busy)
            .onClick(() => { if (!this.onBackPress()) this.settings = true; })
        }.width('100%')
        if (this.accountID) {
          Column({ space: 14 }) {
            Text('公司 VPN 账号').fontSize(20).fontWeight(FontWeight.Bold)
            TextInput({ placeholder: '用户名', text: this.username }).onChange((v: string) => { this.username = v; })
            TextInput({ placeholder: '密码', text: this.password }).type(InputType.Password)
              .onChange((v: string) => { this.password = v; })
            Button('保存账号').enabled(!this.busy && !!this.username.trim() && !!this.password && this.phase === '未连接')
              .onClick(() => { this.saveAccount(); })
            if (this.notice) { Text(this.notice) }
          }.width('100%').padding(20).backgroundColor($r('app.color.surface')).borderRadius(22)
        } else if (this.sceneView) {
          Column({ space: 10 }) {
            Button(this.sceneView.scenario.name || this.sceneView.scenario.id).enabled(!this.busy)
              .bindMenu(this.choices.map((item: ScenarioChoice): MenuElement => ({ value: this.sceneName(item),
                action: () => { this.showScene(item.id); } } as MenuElement)))
            Text('场景出口').fontSize(20).fontWeight(FontWeight.Bold)
            ForEach([this.sceneView.scenario.line_id], (line: string) => {
              this.exitRow('默认出口', line, '')
            }, (line: string) => line)
            if (this.sceneView.scenario.source_order) { Text('匹配顺序沿用导入配置').fontSize(14) }
            ForEach(this.sceneView.scenario.bindings, (binding: SceneBinding) => {
              this.exitRow(this.nameFor(this.sceneView?.rules || [], binding.rule_id) +
                (binding.partial ? '（部分条件）' : ''), binding.line_id, binding.rule_id)
            }, (binding: SceneBinding) => JSON.stringify(binding))
            if (this.notice) { Text(this.notice) }
          }.alignItems(HorizontalAlign.Start).width('100%').padding(20)
            .backgroundColor($r('app.color.surface')).borderRadius(22)
        } else if (this.diagnostics) {
          Column({ space: 12 }) {
            Text('会话诊断').fontSize(22).fontWeight(FontWeight.Bold)
            Text('VPN · ' + this.phase)
            Text('可用场景 · ' + this.choices.length.toString())
            Text(this.notice || '暂无操作提示')
          }.alignItems(HorizontalAlign.Start).width('100%').padding(22)
            .backgroundColor($r('app.color.surface')).borderRadius(22)
        } else if (this.settings) {
          if (this.wide) {
            Row({ space: 20 }) {
              Column({ space: 8 }) {
                ForEach(['通用', '配置', '诊断'], (group: string) => {
                  Button(group).width('100%').borderRadius(8)
                    .backgroundColor(this.settingsGroup === group ? $r('app.color.accent') : $r('app.color.surface'))
                    .fontColor(this.settingsGroup === group ? $r('app.color.surface') : $r('app.color.ink'))
                    .onClick(() => { this.settingsGroup = group; })
                })
              }.width(180)
              Column() { this.settingsContent() }.layoutWeight(1)
            }.alignItems(VerticalAlign.Top).width('100%')
          } else { this.settingsContent() }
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
              ForEach(this.choices, (item: ScenarioChoice) => {
                Row({ space: 14 }) {
                  Text(this.sceneName(item)).fontWeight(FontWeight.Medium).layoutWeight(1)
                  Radio({ value: item.id, group: 'scenario' }).checked(this.selected === item.id).hitTestBehavior(HitTestMode.None)
                }.width('100%').padding(this.wide ? 9 : 16).backgroundColor($r('app.color.surface')).borderRadius(16)
                  .border({ width: this.selected === item.id ? 1.5 : 0, color: $r('app.color.accent') })
                  .enabled(!this.busy && !this.commandPending).onClick(() => { this.selectScene(item.id); })
              }, (item: ScenarioChoice) => item.id)
            }
          }.width('100%').alignItems(HorizontalAlign.Start)
          if (this.accounts.length) {
            Column({ space: 10 }) {
              Text('账号').fontSize(15).fontWeight(FontWeight.Bold)
              ForEach(this.accounts, (item: ScenarioChoice) => {
                Button((item.name || 'VPN') + ' · 账号').width('100%').height(52)
                  .backgroundColor($r('app.color.surface')).fontColor($r('app.color.ink')).borderRadius(16)
                  .enabled(!this.busy && this.phase === '未连接')
                  .onClick(() => { this.notice = ''; this.accountID = item.id; })
              }, (item: ScenarioChoice) => item.id)
            }.width('100%').alignItems(HorizontalAlign.Start)
          }
          if (this.notice) { Text(this.notice).width('100%').fontSize(14) }
        }
      }.width('100%').constraintSize({ maxWidth: this.wide ? (this.settings || this.diagnostics || this.sceneView ? 810 : 360) : 560 }).padding({ left: 20, right: 20, top: 24, bottom: 28 })
    }.width('100%').height('100%').align(Alignment.Top).backgroundColor($r('app.color.canvas'))
      .onAreaChange((_old: Area, area: Area) => { this.wide = Number(area.width) >= 700; this.viewportHeight = Number(area.height); })
  }
}
