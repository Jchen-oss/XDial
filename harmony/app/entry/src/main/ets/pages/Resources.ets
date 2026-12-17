import { localize } from '../Language';
import { picker, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { loadProfile } from '../Profile';
import bridge from 'libxdialbridge.so';
import { currentWifi } from '../Automatic';
import { ResourceForm } from './ResourceForm';
import { ResourceDraft, resource, updateResource, Catalog, Choice, Edit, catalog, saveScene, label } from '../Catalog';

class ResourceRowArgs {
  title: string = '';
  subtitle: string = '';
  icon: Resource | string = $r('sys.symbol.circle');
  tint: Resource = $r('app.color.accent');
  enabled: boolean = true;
  disclosure?: boolean;
}

class OfflineRule {
  id: string = '';
  name: string = '';
  cache_key: string = '';
  state: string = '';
}

@Component
export struct Resources {
  private local(value: string): string { return localize(value, this.lang); }
  @Link @Watch('editorChanged') resourceOpen: boolean;
  @Consume lang: string;
  @State offlineRules: OfflineRule[] = [];
  @State countries: string = '';
  private tr(zh: string, en: string): string { return this.lang === 'en' ? en : zh; }
  private protectedRule(id: string): boolean {
    return id === 'xdial-connectivity-direct' || id === 'xdial-connectivity-anyconnect';
  }
  private summary(index: number): string {
    const card = this.saved.cards[index];
    if (!card?.target) return this.tr('还没有设置出口', 'No exit set yet');
    return card.count ? this.tr(card.count + this.tr(' 条分流规则，其余走', ' rules, otherwise via ') + card.target,
      card.count + ' rules, otherwise via ' + card.target) : this.tr('全部流量走' + card.target, 'All traffic via ' + card.target);
  }
  @State tab: string = '线路';
  back: () => void = () => {};
  private scroller: Scroller = new Scroller();
  chooseScene: (id: string) => Promise<void> = async () => {};
  @Prop initialScene: string = '';
  @Prop saved: Catalog;
  @Prop idle: boolean;
  @Link busy: boolean;
  @Link notice: string;
  reload: () => Promise<void> = async () => {};
  @State detail: Catalog = new Catalog();
  @State ssids: string = '';
  @State name: string = '';
  @State line: string = '';
  @State exits: Edit[] = [];
  @State creating: boolean = false;
  @State error: string = '';
  @State draft: ResourceDraft = new ResourceDraft();
  @State editing: boolean = false;
  private dir: string = '';

  aboutToAppear(): void {
    this.dir = this.getUIContext().getHostContext()!.filesDir;
    if (this.initialScene) {
      this.tab = '场景';
      this.open(this.initialScene);
    }
  }

  private editorChanged(): void {
    this.scroller.scrollEdge(Edge.Top);
    if (this.resourceOpen) return;
    this.detail = new Catalog();
    this.creating = false;
    this.ssids = '';
    this.clearDraft();
  }

  private addWifi(): void {
    this.error = '';
    try {
      const wifi = currentWifi();
      if (!wifi) {
        this.error = '当前没有连接 Wi-Fi，或无法读取名称';
        this.scroller.scrollEdge(Edge.Top);
        return;
      }
      if (!this.ssids.split('\n').some((v: string) => v.trim() === wifi)) {
        this.ssids = this.ssids.trim() ? this.ssids.trim() + '\n' + wifi : wifi;
      }
    } catch {
      this.error = '无法读取当前 Wi-Fi 名称，请手动输入';
    }
  }

  private clearDraft(): void {
    this.editing = false;
    this.draft = new ResourceDraft();
    this.error = '';
  }

  private async display(line: boolean, id: string = ''): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    this.error = '';
    this.notice = '';
    try {
      this.draft = await resource(this.dir, line, id);
      this.editing = true;
      this.resourceOpen = true;
    } catch {
      this.error = '无法读取资源';
    } finally {
      this.busy = false;
    }
  }

  private async commit(remove: boolean): Promise<void> {
    if (this.busy || !this.idle) return;
    this.busy = true;
    try {
      await updateResource(this.dir, this.draft, remove);
      this.resourceOpen = false;
      await this.reload();
      if (this.tab === '规则') await this.refreshOfflineRules().catch(() => this.offlineRules = []);
      this.notice = remove ? '已删除' : '已保存。请在场景中选择对应的规则和线路。';
    } catch {
      this.error = remove ? '无法删除，请先解除场景引用' : '无法保存，请核对输入和配置大小';
    } finally {
      this.busy = false;
    }
  }

  private async open(id: string): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    this.error = '';
    try {
      this.detail = await catalog(this.dir, id);
      this.countries = this.detail.conditions?.countries.join(' ') || '';
      this.ssids = this.detail.conditions?.ssids.join('\n') || '';
      this.name = this.detail.scenario?.name || id;
      this.exits = [];
      this.line = this.detail.scenario ? this.detail.scenario.line_id :
        (this.detail.lines.find((l: Choice) => l.enabled && l.id === 'direct')?.id ||
          this.detail.lines.find((l: Choice) => l.enabled)?.id || '');
      this.creating = !id;
      this.notice = '';
      this.resourceOpen = true;
    } catch {
      this.error = '无法读取场景';
    } finally {
      this.busy = false;
    }
  }

  private async save(deleting: boolean = false): Promise<void> {
    if (this.busy || !this.idle) return;
    const scene = this.detail.scenario;
    const edits: Edit[] = [];
    if (deleting) {
      if (!scene || scene.id === this.detail.selected) return;
      edits.push({ action: 'delete' });
    } else {
      const name = this.name.trim();
      if (!scene) {
        edits.push({ action: 'create', name: name, line_id: this.line });
      } else {
        if (name !== (scene.name || scene.id)) edits.push({ action: 'rename', name: name });
        if (this.line !== scene.line_id) edits.push({ action: 'default', line_id: this.line });
      }
      for (const exit of this.exits) edits.push(exit);
    }
    const original = this.detail.conditions?.ssids.join('\n') || '';
    this.busy = true;
    this.error = '';
    try {
      const changed = !deleting && (original !== this.ssids ||
        (this.detail.conditions?.countries.join(' ') || '') !== this.countries);
      await saveScene(this.dir, scene?.id || '', edits, changed ? this.ssids : undefined, this.countries);
      await this.reload();
      this.resourceOpen = false;
      this.notice = deleting ? '场景已删除' : '场景已保存';
    } catch {
      this.error = deleting ? '无法删除该场景' : '未保存，请检查名称、线路、规则和 Wi-Fi 条件';
      this.scroller.scrollEdge(Edge.Top);
    } finally {
      this.busy = false;
    }
  }

  private remove(): void {
    this.getUIContext().showAlertDialog({
      title: this.tr('删除场景？', 'Delete scenario?'), message: this.tr('仅删除这个场景，保留线路和规则。', 'Lines and rules will be kept.'),
      primaryButton: { value: this.tr('取消', 'Cancel'), action: () => {} },
      secondaryButton: { value: this.tr('删除', 'Delete'), fontColor: $r('app.color.danger'), action: () => this.save(true) }
    });
  }

  private bound(id: string): string {
    const edit = this.exits.find(e => e.rule_id === id);
    if (edit) return edit.line_id || '';
    return this.detail.scenario?.bindings.find(b => b.rule_id === id)?.line_id || '';
  }

  private stage(rule: string, line: string): void {
    if (!rule) {
      this.line = line;
      return;
    }
    const next = this.exits.filter(e => e.rule_id !== rule);
    const original = this.detail.scenario?.bindings.find(b => b.rule_id === rule)?.line_id || '';
    if (line !== original) next.push({ action: line ? 'bind' : 'unbind', rule_id: rule, line_id: line });
    this.exits = next;
  }

  private options(rule: string): MenuElement[] {
    const items: MenuElement[] = [];
    for (const l of this.detail.lines) {
      if (!l.enabled) continue;
      items.push({ value: l.name || l.id, action: () => this.stage(rule, l.id) } as MenuElement);
    }
    if (rule && this.bound(rule)) {
      items.push({ value: this.tr('取消绑定', 'Unbind'), action: () => this.stage(rule, '') } as MenuElement);
    }
    return items;
  }

  @Builder
  entry(title: string, subtitle: string) {
    Row({ space: 12 }) {
      Text(title).layoutWeight(1).fontSize(16).fontColor($r('app.color.ink'))
      Text(subtitle).fontSize(14).fontColor($r('app.color.ink_secondary')).constraintSize({ maxWidth: '55%' })
    }.width('100%').padding(16).constraintSize({ minHeight: 50 }).accessibilityGroup(true)
  }

  private async refreshOfflineRules(): Promise<void> {
    const dir = this.dir;
    const view = bridge.document(await loadProfile(dir), 'offline_rules', dir, 0);
    this.offlineRules = JSON.parse(view) as OfflineRule[];
  }

  private async importOfflineRule(rule: OfflineRule): Promise<void> {
    const dir = this.dir;
    if (this.busy || !this.idle) return;
    this.busy = true;
    try {
      const files = await new picker.DocumentViewPicker(this.getUIContext().getHostContext()!).select({ maxSelectNumber: 1 });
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
      const input = JSON.stringify({ base: dir, id: rule.id, key: rule.cache_key, data: data });
      bridge.document(await loadProfile(dir), 'offline_import', input, 0);
      await this.refreshOfflineRules();
      this.notice = this.tr('已校验并保存离线规则', 'Offline rules validated and saved');
    } catch (e) { this.notice = this.tr('规则导入失败，请检查文件格式及大小（上限 1 MiB）', 'Rule import failed. Check the file format and size (limit 1 MiB).'); }
    finally { this.busy = false; }
  }

  @Builder
  resourceRow(args: ResourceRowArgs) {
    Row({ space: 12 }) {
      Row() {
        if (typeof args.icon === 'string') {
          Shape() {
            Path().commands(args.icon).fill(Color.Transparent)
              .stroke(args.tint).strokeWidth('1.6px').strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round)
          }.width(20).height(20).viewPort({ width: '24px', height: '24px' }).accessibilityLevel('no')
        } else {
          SymbolGlyph(args.icon).fontSize(20).fontColor([args.tint]).accessibilityLevel('no')
        }
      }.width(22).justifyContent(FlexAlign.Center)
      Column({ space: 4 }) {
        Text(args.title).fontSize(16).fontColor($r('app.color.ink'))
        if (args.subtitle) { Text(args.subtitle).fontSize(13).fontColor($r('app.color.ink_secondary')) }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (!args.enabled) {
        Text(this.tr('停用', 'Off')).fontSize(13).fontColor($r('app.color.ink_secondary'))
      }
      if (args.disclosure) {
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13)
          .fontColor([$r('app.color.ink_secondary')]).accessibilityLevel('no')
      }
    }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .accessibilityGroup(true)
  }

  @Builder
  resourceEmpty(icon: Resource, title: string) {
    Column({ space: 12 }) {
      SymbolGlyph(icon).fontSize(32).fontColor([$r('app.color.ink_secondary')]).accessibilityLevel('no')
      Text(title).fontSize(18).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
    }.width('100%').constraintSize({ minHeight: 176 }).justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.surface')).borderRadius(22)
  }

  private lineIcon(type: string): Resource | string {
    switch (type) {
      case 'direct': return $r('sys.symbol.arrow_right');
      case 'vpn':
        return 'M3 21V3h11v18H3z M14 9h7v12h-7 M7 7h3 M7 11h3 M7 15h3 M17 13h1 M17 17h1';
      case 'tailscale': return $r('sys.symbol.arrowshape_3_triangle_path');
      default:
        return 'M12 2a10 10 0 1 0 0 20a10 10 0 1 0 0-20z ' +
          'M12 2c-3 2-4.5 5.7-4.5 10S9 20 12 22 M12 2c3 2 4.5 5.7 4.5 10s-1.5 8-4.5 10 M3 8h18 M3 16h18';
    }
  }

  private lineType(type: string): string {
    switch (type) {
      case 'direct': return 'Direct';
      case 'vpn': return 'AnyConnect';
      case 'shadowsocks': return 'Shadowsocks';
      case 'trojan': return 'Trojan';
      case 'tailscale': return 'Tailscale';
      case 'vmess': return 'VMess';
      default: return type;
    }
  }

  @Builder
  linesSettings() {
    Column({ space: 12 }) {
      if (this.saved.lines.length) {
        Column() {
          ForEach(this.saved.lines, (line: Choice, index: number) => {
            if (index) { Divider().margin({ left: 50, right: 16 }) }
            if (line.type !== 'direct') {
              Button({ type: ButtonType.Normal }) {
                this.resourceRow({ title: line.name || line.id, subtitle: this.lineType(line.type), icon: this.lineIcon(line.type),
                  tint: line.type === 'tailscale' ? $r('app.color.warning') : $r('app.color.accent'),
                  enabled: line.enabled, disclosure: true })
              }.width('100%').padding(0).backgroundColor(Color.Transparent).enabled(this.idle && !this.busy)
                .onClick(() => { this.display(true, line.id); })
            } else {
              this.resourceRow({ title: line.type === 'direct' && (!line.name || line.name === 'direct') ? this.tr('直连', 'Direct') : line.name,
                subtitle: this.lineType(line.type), icon: this.lineIcon(line.type),
                tint: $r('app.color.accent'), enabled: line.enabled })
            }
          }, (line: Choice) => JSON.stringify(line))
        }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(22)
      } else {
        this.resourceEmpty($r('sys.symbol.arrowshape_3_triangle_path'), this.tr('暂无线路', 'No lines'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  private ruleSummary(rule: Choice): string {
    if (rule.type === 'url') return this.tr('远程规则集', 'Remote rule set');
    return this.tr(rule.domains + ' 个域名 · ' + rule.cidrs + ' 个 CIDR',
      rule.domains + ' domains · ' + rule.cidrs + ' CIDRs');
  }

  @Builder
  rulesSettings() {
    Column({ space: 18 }) {
      if (this.saved.rules.length) {
        Column() {
          ForEach(this.saved.rules, (rule: Choice, index: number) => {
            if (index) { Divider().margin({ left: 50, right: 16 }) }
            Button({ type: ButtonType.Normal }) {
              this.resourceRow({ title: rule.name || rule.id, subtitle: this.ruleSummary(rule), icon: this.protectedRule(rule.id) ? $r('sys.symbol.lock_shield_fill') :
                  (rule.enabled ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle')),
                tint: this.protectedRule(rule.id) ? $r('app.color.accent') :
                  (rule.enabled ? $r('app.color.success') : $r('app.color.ink_secondary')),
                enabled: rule.enabled, disclosure: true })
            }.width('100%').padding(0).backgroundColor(Color.Transparent).enabled(this.idle && !this.busy)
              .onClick(() => { this.display(false, rule.id); })
          }, (rule: Choice) => JSON.stringify(rule))
        }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(22)
      } else {
        this.resourceEmpty($r('sys.symbol.list_bullet_square'), this.tr('暂无规则', 'No rules'))
      }
      if (this.offlineRules.length) {
        Column({ space: 8 }) {
          Text(this.tr('离线规则', 'Offline Rules')).fontWeight(FontWeight.Bold)
          Column() {
            ForEach(this.offlineRules, (rule: OfflineRule, index: number) => {
              if (index) { Divider() }
              Button(rule.name + ' · ' + (rule.state === 'valid' ? this.tr('已缓存', 'Cached') : (rule.state === 'stale' ? this.tr('更新缓存', 'Update cache') : this.tr('导入文件', 'Import file'))))
                .width('100%').backgroundColor(Color.Transparent).fontColor($r('app.color.accent'))
                .enabled(!this.busy && this.idle).onClick(() => this.importOfflineRule(rule))
            }, (rule: OfflineRule) => rule.cache_key + rule.state)
          }.backgroundColor($r('app.color.surface')).borderRadius(16)
        }.alignItems(HorizontalAlign.Start).width('100%')
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  scenariosSettings() {
    Column({ space: 12 }) {
      if (this.saved.scenarios.length) {
        Column() {
          ForEach(this.saved.scenarios, (item: Choice, index: number) => {
            if (index) { Divider().margin({ left: 50, right: 16 }) }
            Button({ type: ButtonType.Normal }) {
              this.resourceRow({ title: item.name || item.id, subtitle: this.summary(index), icon: this.saved.selected === item.id ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'),
                tint: this.saved.selected === item.id ? $r('app.color.success') : $r('app.color.ink_secondary'), enabled: true, disclosure: true })
            }.width('100%').padding(0).backgroundColor(Color.Transparent).enabled(!this.busy)
              .accessibilityDescription(this.saved.selected === item.id ? this.tr('当前场景', 'Current Scenario') : '')
              .onClick(() => { this.open(item.id); })
          }, (item: Choice) => JSON.stringify(item))
        }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(22)
      } else {
        this.resourceEmpty($r('sys.symbol.square_grid_2x2'), this.tr('暂无场景', 'No scenes'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  editor() {
    Column({ space: 8 }) {
      Text(this.tr('基本信息', 'Basics')).fontSize(14).fontColor($r('app.color.ink_secondary'))
      Column() {
        TextInput({ text: this.name, placeholder: this.tr('场景名称', 'Scenario name') }).maxLength(80)
          .backgroundColor(Color.Transparent).onChange((text: string) => this.name = text)
        Divider().color($r('app.color.hairline')).margin({ left: 16, right: 16 })
        Column() {
          Row() {
            Text(this.tr('默认出口', 'Default exit')).fontSize(16).layoutWeight(1).fontColor($r('app.color.ink'))
            Text((label(this.detail.lines, this.line) || this.tr('未设置', 'Not set')) + '  ›').fontSize(14)
              .constraintSize({ maxWidth: '55%' }).fontColor($r('app.color.ink_secondary'))
          }.width('100%').padding(16).accessibilityGroup(true)
        }.bindMenu(this.options(''))
      }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
      Text(this.tr('自动选择', 'Automatic selection')).fontSize(14).fontColor($r('app.color.ink_secondary')).margin({ top: 10 })
      Column() {
        TextArea({ text: this.ssids, placeholder: this.tr('Wi-Fi 名称，每行一个，区分大小写', 'Wi-Fi names, one per line, case-sensitive') }).height(90)
          .backgroundColor(Color.Transparent).onChange((v: string) => this.ssids = v)
        Divider().color($r('app.color.hairline')).margin({ left: 16, right: 16 })
        TextInput({ text: this.countries, placeholder: this.tr('地区代码，如 CN US *', 'Region codes, e.g. CN US *') })
          .backgroundColor(Color.Transparent).onChange((v: string) => this.countries = v)
        Divider().color($r('app.color.hairline')).margin({ left: 16, right: 16 })
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.wifi')).fontSize(18).fontColor([$r('app.color.accent')])
          Text(this.tr('加入当前 Wi-Fi', 'Add Current Wi-Fi')).layoutWeight(1).fontColor($r('app.color.accent'))
        }.width('100%').padding(16).accessibilityGroup(true).onClick(() => this.addWifi())
      }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
      Text(this.tr('Wi-Fi 优先。地区使用两位代码，* 表示其他地区。', 'Wi-Fi takes priority. Use two-letter region codes or * for other regions.'))
        .fontSize(13).fontColor($r('app.color.ink_secondary')).padding({ left: 14, right: 14 })
      Text(this.tr('分流绑定', 'Rule Bindings')).fontSize(14).fontColor($r('app.color.ink_secondary')).margin({ top: 10 })
      Column() {
        ForEach(this.detail.rules, (r: Choice) => {
          Column() {
            this.entry(r.name || r.id, (label(this.detail.lines, this.bound(r.id)) || this.tr('未绑定', 'Unbound')) + '  ›')
          }.enabled(r.enabled && r.id !== 'xdial-connectivity-direct' && r.id !== 'xdial-connectivity-anyconnect')
          .bindMenu(this.options(r.id))
        }, (r: Choice) => JSON.stringify([r.id, this.bound(r.id)]))
        if (!this.detail.rules.length) {
          Text(this.tr('暂无规则绑定', 'No rule bindings')).width('100%').padding(16).fontSize(14).fontColor($r('app.color.ink_secondary'))
        }
      }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
      if (this.detail.scenario && this.idle) {
        Button({ type: ButtonType.Normal }) {
          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.checkmark_circle')).fontSize(18).fontColor([$r('app.color.accent')])
            Text(this.detail.scenario.id === this.detail.selected ? this.tr('当前场景', 'Current Scenario') :
              this.tr('设为当前场景', 'Use This Scenario')).layoutWeight(1).fontColor($r('app.color.accent'))
          }.width('100%')
        }.width('100%').height(48).borderRadius(22).backgroundColor($r('app.color.surface'))
        .enabled(this.detail.scenario.id !== this.detail.selected)
        .onClick(async () => {
          const id = this.detail.scenario?.id || '';
          await this.chooseScene(id);
          if (this.saved.selected === id) this.resourceOpen = false;
        })
      }
      if (this.detail.scenario && this.detail.scenario.id !== this.detail.selected) {
        Button(this.tr('删除场景', 'Delete Scenario')).height(48).width('100%').fontColor($r('app.color.danger'))
          .backgroundColor($r('app.color.surface')).onClick(() => this.remove())
      }
    }.width('100%').alignItems(HorizontalAlign.Start).enabled(this.idle && !this.busy)
  }

  @Builder
  segment(title: string) {
    Button(this.local(title)).type(ButtonType.Normal).height(36).layoutWeight(1).padding(0).borderRadius(8)
      .backgroundColor(this.tab === title ? $r('app.color.surface') : Color.Transparent)
      .fontColor(this.tab === title ? $r('app.color.accent') : $r('app.color.ink'))
      .fontWeight(this.tab === title ? FontWeight.Medium : FontWeight.Normal)
      .accessibilityDescription(this.tab === title ? this.tr('已选择', 'Selected') : '').enabled(!this.busy)
      .onClick(() => {
        this.tab = title;
        if (title === '规则' && this.saved.scenarios.length) this.refreshOfflineRules().catch(() => this.offlineRules = []);
        this.error = '';
        this.notice = '';
        this.scroller.scrollEdge(Edge.Top);
      })
  }

  @Builder
  header() {
    Row() {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(16).fontColor([$r('app.color.accent')])
          Text(this.resourceOpen ? this.local(this.tab) : this.tr('设置', 'Settings')).fontSize(15).fontColor($r('app.color.accent'))
        }
      }.width(84).height(44).padding(0).backgroundColor(Color.Transparent)
      .accessibilityText(this.resourceOpen ? this.tr('返回列表', 'Back to list') : this.tr('返回设置', 'Back to settings')).enabled(!this.busy).onClick(this.back)
      Text(this.resourceOpen ? ((this.creating || (this.editing && this.draft.Creating)) ? this.tr('新建', 'New ') : this.tr('编辑', 'Edit ')) +
        this.local(this.tab) : this.tr('线路与规则', 'Lines & Rules')).fontSize(18).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        .layoutWeight(1).textAlign(TextAlign.Center)
      Row() {
        if (!this.resourceOpen) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.plus')).fontSize(24).fontColor([$r('app.color.accent')])
          }.width(44).height(44).backgroundColor(Color.Transparent).accessibilityText(this.tr('新建', 'New ') + this.local(this.tab))
          .enabled(this.idle && !this.busy && this.saved.scenarios.length > 0)
          .onClick(() => {
            if (this.tab === '场景') this.open('');
            else this.display(this.tab === '线路');
          })
        } else if (!this.editing) {
          Button(this.tr('保存', 'Save')).height(36).fontColor($r('app.color.accent')).backgroundColor($r('app.color.surface'))
            .enabled(this.idle && !this.busy && !!this.name.trim() && (!this.creating || !!this.line))
            .onClick(() => this.save())
        } else if (this.draft.Type !== 'direct' && !this.protectedRule(this.draft.ID)) {
          Button(this.tr('保存', 'Save')).height(36).fontColor($r('app.color.accent')).backgroundColor($r('app.color.surface'))
            .enabled(this.idle && !this.busy && !!this.draft.Name.trim()).onClick(() => this.commit(false))
        }
      }.width(84).justifyContent(FlexAlign.End)
    }.width('100%')
  }

  build() {
    Column({ space: 8 }) {
      this.header()
      if (!this.resourceOpen) {
        Row({ space: 3 }) {
          this.segment('线路')
          this.segment('规则')
          this.segment('场景')
        }.width('100%').padding(3).borderRadius(11).backgroundColor($r('app.color.hairline'))
      }
      Scroll(this.scroller) {
        Column({ space: 14 }) {
          if (this.error || this.notice) {
            Text(this.local(this.error || this.notice)).fontColor(this.error ? $r('app.color.danger') : $r('app.color.ink_secondary'))
          }
          if (!this.idle) {
            Text(this.tr('断开后可编辑配置', 'Disconnect to edit configuration')).fontSize(14).fontColor($r('app.color.ink_secondary'))
          }
          if (this.editing) {
            ResourceForm({ resourceDraft: $draft, resourceGroup: this.tab === '线路' ? 'lines' : 'rules', editable: this.idle && !this.busy,
              submit: (remove: boolean) => this.commit(remove) })
          } else if (this.creating || this.detail.scenario) {
            this.editor()
          } else if (this.saved.scenarios.length) {
            if (this.tab === '线路') {
              this.linesSettings()
            } else if (this.tab === '规则') {
              this.rulesSettings()
            } else {
              this.scenariosSettings()
            }
          } else {
            Text('请先在设置中导入配置或选择直连。').fontColor($r('app.color.ink_secondary'))
          }
        }.width('100%').padding({ top: 8, bottom: 28 })
      }.width('100%').layoutWeight(1).align(Alignment.Top)
    }.width('100%').height('100%').constraintSize({ maxWidth: 620 }).padding({ top: 8, left: 16, right: 16 })
  }
}
