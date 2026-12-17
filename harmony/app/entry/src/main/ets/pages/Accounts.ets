import { localize } from '../Language';
import { Account, updateAccount } from '../Catalog';

@Component
export struct Accounts {
  @Consume lang: string;
  private tr(zh: string, en: string): string { return this.lang === 'en' ? en : zh; }
  @Prop items: Account[];
  @Prop blocked: boolean = false;
  @Prop compact: boolean = false;
  open: (item: Account) => void = () => {};

  build() {
    Column({ space: this.compact ? 8 : 10 }) {
      Text(this.tr('账号', 'Account')).fontSize(this.compact ? 14 : 15).fontWeight(this.compact ? FontWeight.Medium : FontWeight.Bold)
        .fontColor($r('app.color.ink_secondary')).padding({ left: this.compact ? 12 : 0 })
      ForEach(this.items, (item: Account) => {
        Row({ space: 14 }) {
          if (this.compact) {
            Stack({ alignContent: Alignment.Center }) {
              Circle().width(32).height(32).fill($r('app.color.accent'))
              Column({ space: 2 }) {
                Circle().width(8).height(8).fill($r('app.color.surface'))
                Row().width(15).height(9).borderRadius(6).backgroundColor($r('app.color.surface'))
              }.alignItems(HorizontalAlign.Center)
            }.width(36).height(36).accessibilityLevel('no')
          } else {
            Text(item.user ? '●' : '+').width(44).height(44).textAlign(TextAlign.Center).fontSize(20)
              .fontWeight(FontWeight.Bold).borderRadius(22)
              .fontColor($r('app.color.surface')).backgroundColor($r('app.color.accent'))
          }
          Column({ space: 3 }) {
            Text(item.name || this.tr('VPN 账号', 'VPN Account')).fontWeight(FontWeight.Bold).fontSize(17).fontColor($r('app.color.ink'))
            Text(item.user || this.tr('未登录', 'Not signed in')).fontSize(14).fontColor($r('app.color.ink_secondary')).maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Text('›').fontSize(20).fontColor($r('app.color.ink_secondary'))
        }.width('100%').padding(16).backgroundColor($r('app.color.surface')).borderRadius(22)
        .enabled(!this.blocked).opacity(this.blocked ? 0.5 : 1)
        .accessibilityGroup(true).accessibilityText((item.name || this.tr('VPN 账号', 'VPN Account')) + '，' + (item.user || this.tr('未登录', 'Not signed in'))).onClick(() => this.open(item))
      }, (item: Account) => JSON.stringify(item))
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct AccountEditor {
  @Consume lang: string;
  private tr(zh: string, en: string): string { return this.lang === 'en' ? en : zh; }
  private local(value: string): string { return localize(value, this.lang); }
  @Prop item: Account;
  @Prop idle: boolean;
  @Link busy: boolean;
  @State username: string = '';
  @State password: string = '';
  @State error: string = '';
  done: () => Promise<void> = async () => {};

  aboutToAppear(): void { this.username = this.item.user; }
  aboutToDisappear(): void { this.password = ''; }

  private async save(clear: boolean): Promise<void> {
    if (!this.idle || this.busy || (!clear && (!this.username.trim() || !this.password))) return;
    this.busy = true;
    try {
      await updateAccount(this.getUIContext().getHostContext()!.filesDir, this.item.id,
        clear ? '' : this.username, clear ? '' : this.password);
      this.password = '';
      await this.done();
    } catch {
      this.error = '保存失败，请检查配置后重试';
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 14 }) {
      Text(this.item.name || this.tr('VPN 账号', 'VPN Account')).fontSize(20).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
      Text(this.tr('用户名', 'Username')).fontColor($r('app.color.ink'))
      TextInput({ text: this.username, placeholder: this.tr('用户名', 'Username') }).type(InputType.USER_NAME)
        .enabled(this.idle && !this.busy).onChange((v: string) => this.username = v)
      Text(this.tr('密码', 'Password')).fontColor($r('app.color.ink'))
      TextInput({ text: this.password, placeholder: this.tr('密码', 'Password') }).type(InputType.Password)
        .enabled(this.idle && !this.busy).onChange((v: string) => this.password = v)
      Text(this.idle ? this.tr('账号和密码仅加密保存在本机。此版本尚不支持企业 VPN 连接。', 'Credentials are encrypted on this device. Enterprise VPN transport is not yet available.') : this.tr('请先断开连接再修改账号。', 'Disconnect before editing credentials.'))
        .fontSize(13).fontColor($r('app.color.ink_secondary'))
      if (this.error) { Text(this.local(this.error)).fontColor($r('app.color.danger')) }
      Button(this.tr('保存账号', 'Save Account')).width('100%').height(48).backgroundColor($r('app.color.accent'))
        .fontColor($r('app.color.surface')).enabled(this.idle && !this.busy && !!this.username.trim() && !!this.password)
        .onClick(() => this.save(false))
      if (this.item.user) {
        Button(this.tr('退出账号', 'Sign Out')).width('100%').backgroundColor(Color.Transparent).fontColor($r('app.color.danger'))
          .enabled(this.idle && !this.busy).onClick(() => this.getUIContext().showAlertDialog({
            title: this.tr('退出账号？', 'Sign out?'), message: this.tr('将清除这条线路保存在本机的用户名和密码。', 'Remove the saved credentials for this line from this device.'),
            primaryButton: { value: this.tr('取消', 'Cancel'), action: () => {} },
            secondaryButton: { value: this.tr('退出', 'Sign Out'), action: () => this.save(true) }
          }))
      }
    }.alignItems(HorizontalAlign.Start).padding(20).width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
  }
}
