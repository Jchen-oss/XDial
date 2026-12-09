// Spike UI: self-test the core in the app process, start/stop the VPN extension,
// and fetch a page through the TUN (this UI process is not VPN-protected).
import { common } from '@kit.AbilityKit';
import { vpnExtension, http } from '@kit.NetworkKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { ProfileView, ScenarioChoice, profileAction, readProfile, saveProfile } from '../common/ProfileStore';
import { LengthMetrics } from '@kit.ArkUI';
import { call, clearStatus, prepareCore, readStatus, REMOTE_PROFILE } from '../common/CoreBridge';

import { beginRequest, endRequest, requested, vpnWant } from '../common/VpnRecovery';

@Entry
@Component
struct Index {
  @State lines: string[] = [];
  @State vpnStatus: string = '';
  private ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  @State choices: ScenarioChoice[] = [];
  @State selected: string = '';
  @State busy: boolean = false;

  aboutToAppear(): void {
    this.refreshChoices().catch(() => this.log('无法读取已保存的 Profile'));
  }

  private async refreshChoices(): Promise<void> {
    const view = JSON.parse(await readProfile(this.ctx.filesDir)) as ProfileView;
    this.choices = view.scenarios;
    this.selected = view.active_scenario_id;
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
    } catch (e) { this.log('导入失败：' + (e as Error).message); }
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
        this.vpnStatus = readStatus(dir);
      }
      await this.refreshChoices();
    } catch (e) { this.log('选择失败：' + (e as Error).message); }
    finally { this.busy = false; }
  }

  private log(line: string): void {
    this.lines = this.lines.concat([line]);
  }

  private async selfTest(): Promise<void> {
    this.lines = [];
    try {
      await this.selfTestSteps();
    } catch (e) {
      this.log(`self-test threw: ${JSON.stringify(e)} ${(e as Error)?.message ?? ''}`);
    }
  }

  private async selfTestSteps(): Promise<void> {
    const r = await prepareCore(REMOTE_PROFILE, `${this.ctx.filesDir}/ui-state`, (l: string) => this.log(l));
    this.log(`self-test ${r.ok ? 'PASSED' : 'FAILED'}`);
    this.log(`diag: ${await call('diag')}`);
    this.log(`stop: ${await call('stop')}`);
  }

  private async startVpn(): Promise<void> {
    if (this.busy || requested(this.ctx.filesDir)) return;
    const token = beginRequest(this.ctx.filesDir);
    clearStatus(this.ctx.filesDir);
    try {
      await vpnExtension.startVpnExtensionAbility(vpnWant(this.ctx.applicationInfo.name, token));
      this.log(`VPN 扩展已启动，请查看 VPN 状态确认连接结果`);
    } catch (e) {
      endRequest(this.ctx.filesDir, token);
      this.log(`startVpnExtensionAbility failed: ${JSON.stringify(e)}`);
    }
  }

  private async stopVpn(): Promise<void> {
    try {
      const token = requested(this.ctx.filesDir);
      endRequest(this.ctx.filesDir, token);
      await vpnExtension.stopVpnExtensionAbility(vpnWant(this.ctx.applicationInfo.name, token));
      this.log('stopVpnExtensionAbility: ok');
    } catch (e) {
      this.log(`stopVpnExtensionAbility failed: ${JSON.stringify(e)}`);
    }
  }

  private async fetchPage(url: string): Promise<void> {
    const req = http.createHttp();
    const t0 = Date.now();
    try {
      const resp = await req.request(url + '?xdial=' + t0.toString(), { usingCache: false, method: http.RequestMethod.GET, connectTimeout: 8000, readTimeout: 8000 });
      const body = typeof resp.result === 'string' ? resp.result : '';
      this.log(`GET ${url} -> ${resp.responseCode} bytes=${body.length} ${Date.now() - t0}ms`);
    } catch (e) {
      this.log(`GET ${url} failed: ${JSON.stringify(e)}`);
    } finally {
      req.destroy();
    }
  }

  build() {
    Column({ space: 8 }) {
      Text('XDial 鸿蒙验证').fontSize(22).fontWeight(FontWeight.Bold)
      Button('导入本地 Profile').enabled(!this.busy).onClick(() => { this.importProfile(); })
      Button('场景 · ' + (this.choices.find((item: ScenarioChoice) => item.id === this.selected)?.name || this.selected))
        .enabled(!this.busy && this.choices.length > 0)
        .bindMenu(this.choices.map((item: ScenarioChoice): MenuElement => ({
          value: item.name || item.id, action: () => { this.selectScene(item.id); }
        } as MenuElement)))
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
        Button('① 核心自检').onClick(() => { this.selfTest(); })
        Button('② 连接 VPN').onClick(() => { this.startVpn(); })
        Button('③ 网页测试').onClick(() => {

          this.fetchPage('https://www.baidu.com/');
          this.fetchPage('https://example.com/');
        })
        Button('DNS 复测').onClick(() => { call('timing').then((r: string) => this.log(r)); })
        Button('④ VPN 状态').onClick(() => { this.vpnStatus = readStatus(this.ctx.filesDir); })
        Button('⑤ 断开').onClick(() => { this.stopVpn(); })
        Button('⑥ 堆栈').onClick(() => { call('stack').then((r: string) => this.log(`stack: ${r}`)); })
      }
      Scroll() {
        Column({ space: 4 }) {
          ForEach(this.lines, (l: string) => { Text(l).fontSize(11).width('100%') })
          Text(this.vpnStatus).fontSize(11).width('100%')
        }
      }.layoutWeight(1).width('100%').align(Alignment.Top)
    }.padding(16).width('100%').height('100%')
  }
}
