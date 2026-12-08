// Spike UI: self-test the core in the app process, start/stop the VPN extension,
// and fetch a page through the TUN (this UI process is not VPN-protected).
import { common, Want } from '@kit.AbilityKit';
import { vpnExtension, http } from '@kit.NetworkKit';
import { LengthMetrics } from '@kit.ArkUI';
import { call, clearStatus, prepareCore, readStatus, REMOTE_PROFILE } from '../common/CoreBridge';

@Entry
@Component
struct Index {
  @State lines: string[] = [];
  @State vpnStatus: string = '';
  private ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;

  private log(line: string): void {
    this.lines = this.lines.concat([line]);
  }

  private vpnWant(profile: string): Want {
    return { bundleName: this.ctx.applicationInfo.name, abilityName: 'XDialVpnAbility', parameters: { 'profile': profile } };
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

  private async startVpn(profile: string): Promise<void> {
    clearStatus(this.ctx.filesDir);
    try {
      await vpnExtension.startVpnExtensionAbility(this.vpnWant(profile));
      this.log(`startVpnExtensionAbility(${profile}): ok`);
    } catch (e) {
      this.log(`startVpnExtensionAbility failed: ${JSON.stringify(e)}`);
    }
  }

  private async stopVpn(): Promise<void> {
    try {
      await vpnExtension.stopVpnExtensionAbility(this.vpnWant('direct'));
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
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
        Button('① 核心自检').onClick(() => { this.selfTest(); })
        Button('② 连接 VPN').onClick(() => { this.startVpn('direct'); })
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
