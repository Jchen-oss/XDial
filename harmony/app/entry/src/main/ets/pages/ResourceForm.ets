import { ResourceDraft } from '../Catalog';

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
class EditorValueArgs { label: string = ''; value: string = ''; picker?: boolean; }
class ResourceField {
  label: string = '';
  value: string = '';
  change: (value: string) => void = () => {};
  type?: InputType;
  multiline?: boolean;
  placeholder?: string;
}

@Component
export struct ResourceForm {
  @Consume lang: string;
  @Link resourceDraft: ResourceDraft;
  @Prop editable: boolean;
  @Prop resourceGroup: string;
  submit: (remove: boolean) => void = () => {};
  private tr(zh: string, en: string): string { return this.lang === 'en' ? en : zh; }
  private canEditResources(): boolean { return this.editable; }
  private protectedRule(id: string): boolean {
    return id === 'xdial-connectivity-direct' || id === 'xdial-connectivity-anyconnect';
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
  private resourceTypeLabel(kind: string): string {
    if (this.resourceGroup === 'lines') return this.lineType(kind);
    switch (kind) {
      case 'url': return 'URL';
      case 'manual': return this.tr('手动', 'Manual');
      case 'application': return this.tr('应用', 'Application');
      case 'group': return this.tr('组合', 'Group');
      case 'native': return this.tr('原生', 'Native');
      default: return kind;
    }
  }

  private resourceTypeOptions(): MenuElement[] {
    const types = this.resourceGroup === 'lines' ? ['vpn', 'shadowsocks'] : ['manual', 'url'];
    return types.map((kind: string): MenuElement => ({
      value: this.resourceTypeLabel(kind),
      action: () => { if (this.resourceDraft.Type !== kind) {
        this.resourceDraft.Password = '';
        this.resourceDraft.Username = '';
        this.resourceDraft.Type = kind;
      } }
    }));
  }

  private confirmDeleteResource(): void {
    const line = this.resourceGroup === 'lines';
    this.getUIContext().showAlertDialog({
      title: line ? this.tr('删除线路？', 'Delete Line?') : this.tr('删除规则？', 'Delete Rule?'),
      message: this.tr('请先解除场景或配置对此条目的引用。', 'Remove references to this item before deleting it.'),
      primaryButton: { value: this.tr('取消', 'Cancel'), action: () => {} },
      secondaryButton: { value: this.tr('删除', 'Delete'), action: () => { this.submit(true); } }
    });
  }

  private canEditDraft(): boolean {
    return this.canEditResources() && !!this.resourceDraft &&
      (this.resourceGroup !== 'rules' || !this.protectedRule(this.resourceDraft.ID));
  }

  private ruleFormatLabel(format: string): string {
    switch (format) {
      case 'srs':
      case 'binary': return 'sing-box .srs';
      case 'json':
      case 'source': return 'sing-box .json';
      case 'text': return this.tr('纯文本列表', 'Plain Text List');
      default: return this.tr('自动', 'Auto');
    }
  }

  private ruleFormatOptions(): MenuElement[] {
    return ['auto', 'srs', 'json', 'text'].map((format: string): MenuElement => ({
      value: this.ruleFormatLabel(format),
      action: () => { if (this.resourceDraft) this.resourceDraft.Format = format; }
    }));
  }

  @Builder
  editorHeading(args: NoteArgs) {
    Text(args.text).fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink_secondary'))
      .padding({ left: 14, right: 14 }).margin({ top: 12 })
  }

  @Builder
  editorNote(note: string) {
    Text(note).fontSize(13).fontColor($r('app.color.ink_secondary')).padding({ left: 14, right: 14 })
  }

  @Builder
  editorDivider() {
    Divider().color($r('app.color.hairline')).margin({ left: 16, right: 16 })
  }

  @Builder
  editorValue(args: EditorValueArgs) {
    Row({ space: 8 }) {
      if (args.label) { Text(args.label).fontSize(16).fontColor($r('app.color.ink')).layoutWeight(1) }
      Text(args.value).fontSize(15).fontColor($r('app.color.ink_secondary'))
      if (args.picker) { SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(12)
          .fontColor([$r('app.color.ink_secondary')]).accessibilityLevel('no') }
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
  }

  @Builder
  editorAction(args: RowArgs, destructive: boolean = false) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 10 }) {
        if (destructive || args.icon) {
          SymbolGlyph(destructive ? $r('sys.symbol.trash') : args.icon).fontSize(18)
            .fontColor([destructive ? $r('app.color.danger') : $r('app.color.accent')]).accessibilityLevel('no')
        }
        Text(args.title).fontSize(16).layoutWeight(1).textAlign(TextAlign.Start)
          .fontColor(destructive ? $r('app.color.danger') : $r('app.color.accent'))
      }.width('100%')
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16 })
      .backgroundColor(Color.Transparent).enabled(args.active).opacity(args.active ? 1 : 0.5).onClick(args.action)
  }

  @Builder
  resourceField(field: ResourceField) {
    if (field.multiline) {
      TextArea({ text: field.value, placeholder: field.placeholder || field.label }).height(112)
        .backgroundColor(Color.Transparent).borderRadius(0).padding({ left: 16, right: 16, top: 12, bottom: 12 })
        .fontSize(15).fontFamily('monospace').fontColor($r('app.color.ink'))
        .placeholderColor($r('app.color.ink_secondary')).accessibilityText(field.label)
        .enabled(this.resourceDraft ? this.canEditDraft() : this.canEditResources()).onChange(field.change)
    } else {
      Row({ space: 12 }) {
        Text(field.label).fontSize(16).fontColor($r('app.color.ink')).constraintSize({ maxWidth: '48%' })
        TextInput({ text: field.value, placeholder: field.type === InputType.Password && !this.resourceDraft.Creating ?
          this.tr('留空保留原密码', 'Keep current password') : '' }).enableAutoFill(false).type(field.type || InputType.Normal).height(48).layoutWeight(1)
          .fontSize(16).textAlign(TextAlign.End).fontColor($r('app.color.ink'))
          .padding(0).borderRadius(0).backgroundColor(Color.Transparent)
          .accessibilityText(field.label).enabled(this.resourceDraft ? this.canEditDraft() : this.canEditResources()).onChange(field.change)
      }.width('100%').padding({ left: 16, right: 16 })
    }
  }

  @Builder
  resourceEditor() {
    if (this.resourceDraft) {
      Column({ space: 8 }) {
        this.editorHeading({ text: this.tr('基本信息', 'Basics') })
        Column() {
          this.resourceField({ label: this.tr('名称', 'Name'), value: this.resourceDraft.Name,
            change: (value: string) => { if (this.resourceDraft) this.resourceDraft.Name = value; } })
          this.editorDivider()
          if (this.resourceDraft.Creating) {
            Button({ type: ButtonType.Normal }) {
              this.editorValue({ label: this.tr('类型', 'Type'), value: this.resourceTypeLabel(this.resourceDraft.Type), picker: true })
            }.width('100%').padding(0).backgroundColor(Color.Transparent)
              .enabled(this.canEditResources()).bindMenu(this.resourceTypeOptions())
          } else {
            this.editorValue({ label: this.tr('类型', 'Type'), value: this.resourceTypeLabel(this.resourceDraft.Type) })
          }
          this.editorDivider()
          Column() {
            this.toggleRow({ title: this.tr('启用', 'Enabled'), on: this.resourceDraft.Enabled,
              change: (enabled: boolean) => { if (this.resourceDraft) this.resourceDraft.Enabled = enabled; } })
          }.width('100%').enabled(this.canEditDraft())
        }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
        if (this.resourceDraft.Type === 'vpn' || this.resourceDraft.Type === 'shadowsocks') {
          this.editorHeading({ text: this.lineType(this.resourceDraft.Type) })
          Column() {
            this.resourceField({ label: this.tr('服务器', 'Server'), value: this.resourceDraft.Server,
              change: (value: string) => { if (this.resourceDraft) this.resourceDraft.Server = value; } })
            this.editorDivider()
            if (this.resourceDraft.Type === 'vpn') {
              this.resourceField({ label: this.tr('用户名', 'Username'), value: this.resourceDraft.Username,
                change: (value: string) => { if (this.resourceDraft) this.resourceDraft.Username = value; } })
            } else {
              this.resourceField({ label: this.tr('端口', 'Port'), value: this.resourceDraft.Port, type: InputType.Number,
                change: (value: string) => { if (this.resourceDraft) this.resourceDraft.Port = value; } })
              this.editorDivider()
              this.resourceField({ label: this.tr('加密方法', 'Method'), value: this.resourceDraft.Method,
                change: (value: string) => { if (this.resourceDraft) this.resourceDraft.Method = value; } })
            }
            this.editorDivider()
            this.resourceField({ label: this.tr('密码', 'Password'), value: this.resourceDraft.Password, type: InputType.Password,
              change: (value: string) => { if (this.resourceDraft) this.resourceDraft.Password = value; } })
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
        } else if (this.resourceDraft.Type === 'manual') {
          this.editorHeading({ text: this.tr('域名（每行一个）', 'Domains (one per line)') })
          Column() {
            this.resourceField({ label: this.tr('域名', 'Domains'), placeholder: 'example.com', value: this.resourceDraft.Domains,
              multiline: true, change: (value: string) => { if (this.resourceDraft) this.resourceDraft.Domains = value; } })
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
          this.editorHeading({ text: this.tr('IP CIDR（每行一个）', 'IP CIDRs (one per line)') })
          Column() {
            this.resourceField({ label: 'IP CIDR', placeholder: '192.0.2.0/24', value: this.resourceDraft.CIDRs,
              multiline: true, change: (value: string) => { if (this.resourceDraft) this.resourceDraft.CIDRs = value; } })
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
        } else if (this.resourceDraft.Type === 'url') {
          this.editorHeading({ text: this.tr('远程规则', 'Remote Rule') })
          Column() {
            this.resourceField({ label: 'URL', value: this.resourceDraft.URL,
              change: (value: string) => { if (this.resourceDraft) this.resourceDraft.URL = value; } })
            this.editorDivider()
            Button({ type: ButtonType.Normal }) {
              this.editorValue({ label: this.tr('格式', 'Format'), value: this.ruleFormatLabel(this.resourceDraft.Format), picker: true })
            }.width('100%').padding(0).backgroundColor(Color.Transparent)
              .enabled(this.canEditDraft()).bindMenu(this.ruleFormatOptions())
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
          this.editorNote(this.tr('请输入 HTTPS 地址。', 'Enter an HTTPS URL.'))
        }
        if (this.resourceGroup === 'rules' && this.protectedRule(this.resourceDraft.ID)) {
          this.editorNote(this.tr('连接验收规则由系统管理。', 'The app manages this connection acceptance rule.'))
        } else if (!this.resourceDraft.Creating) {
          Column() {
            this.editorAction({
              title: this.resourceGroup === 'lines' ? this.tr('删除线路', 'Delete Line') : this.tr('删除规则', 'Delete Rule'),
              active: this.canEditDraft(), action: () => { this.confirmDeleteResource(); }
            }, true)
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface')).margin({ top: 16 })
        }

      }.width('100%').alignItems(HorizontalAlign.Start)
    }
  }
  @Builder
  toggleRow(args: ToggleArgs) {
    Row() {
      Text(args.title).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: args.on })
        .selectedColor($r('app.color.accent'))
        .accessibilityText(args.title).onChange(args.change)
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
  }

  build() { this.resourceEditor() }
}
