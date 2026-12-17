import { ViewState, diagnosticReport } from '../SessionHost';
import { localize } from '../Language';

interface Reading {
  kind: string;
  address?: string;
  elapsed_ms: number;
}

interface ProbeResult {
  readings: Reading[];
  omitted: number;
}

@Component
export struct DiagnosticPage {
  @Consume lang: string;
  @Prop session: ViewState;
  @Prop network: string;
  probe: () => void = () => {};

  private tr(zh: string, en: string): string { return this.lang === 'en' ? en : zh; }

  private report(): string {
    const status = diagnosticReport(this.session, this.network);
    const report = this.lang === 'en' ? status.split('\n').map((line: string) => {
      const fields = line.split('：');
      return fields.map((field: string) => localize(field, this.lang)).join(': ');
    }).join('\n') : status;
    const raw = this.session.egress;
    if (!this.session.connected || !raw || raw === 'pending') return report;
    try {
      const result = JSON.parse(raw) as ProbeResult;
      const rows = result.readings.map((r: Reading) => {
        const line = r.kind === 'direct' ? this.tr('直连', 'Direct') : r.kind === 'vpn' ? 'VPN' : 'Shadowsocks';
        return line + '  ' + (r.address || this.tr('探测失败', 'Failed')) + '  ' + r.elapsed_ms + ' ms';
      });
      if (result.omitted) rows.push(this.tr('未检测线路数：', 'Skipped lines: ') + result.omitted);
      return report + '\n\n' + this.tr('出口地址', 'Egress IP') + '\n' + rows.join('\n');
    } catch {
      return report + '\n' + this.tr('检测失败，请重试', 'Probe failed. Try again.');
    }
  }

  build() {
    Column({ space: 12 }) {
      Button(this.session.egress === 'pending' ? this.tr('正在检测…', 'Checking…') : this.tr('检测出口', 'Check Egress'))
        .type(ButtonType.Capsule).height(40).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.accent')).backgroundColor($r('app.color.surface'))
        .enabled(this.session.connected && this.session.egress !== 'pending' && !this.session.switching)
        .onClick(this.probe)
      Text(this.report()).fontSize(16).fontColor($r('app.color.ink'))
        .fontFamily('monospace').copyOption(CopyOptions.LocalDevice).width('100%')
      Text(this.tr('出口地址仅在此页显示，不包含在分享内容中。', 'Egress addresses are excluded from shared reports.'))
        .fontSize(13).fontColor($r('app.color.ink_secondary'))
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
