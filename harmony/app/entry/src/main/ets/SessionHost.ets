import { appManager } from '@kit.AbilityKit';
import { vpnExtension } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Scenarios, command, Intent, QUERY, REPLY, Snapshot, vpnWant } from './Session';
import { SessionChannel } from './SessionChannel';

export class ViewState {
  title: string = '正在核对会话';
  detail: string = '';
  scenarios: Scenarios = new Scenarios();
  notice: string = '';
  canStart: boolean = false;
  canStop: boolean = false;
}

export class SessionHost {
  private bundle: string;
  private intent: Intent;
  private bus: SessionChannel;
  private update: (s: ViewState) => void;
  private generation: string = '';
  private pending: string = '';
  private visible: boolean = false;
  private disposed: boolean = false;
  private ready: boolean = false;
  private busy: boolean = false;
  private deadline: number = -1;
  private check: number = -1;
  private ticket: string = '';
  private epoch: number = -1;
  private stopping: boolean = false;
  private restarted: boolean = false;

  constructor(dir: string, bundle: string, update: (s: ViewState) => void) {
    this.bundle = bundle;
    this.intent = new Intent(dir);
    this.bus = new SessionChannel(bundle);
    this.update = update;
  }

  async open(): Promise<void> {
    try {
      const stopping = this.intent.stopping();
      this.stopping = !!stopping;
      this.generation = stopping || this.intent.current();
      await this.bus.listen(REPLY, raw => this.receive(raw));
      if (this.disposed) return;
      this.ready = true;
      if (this.visible) this.show();
    } catch {
      this.render('无法核对会话');
    }
  }

  private render(title: string, detail: string = '', state?: Snapshot): void {
    if (this.disposed) return;
    const view = new ViewState();
    this.ticket = '';
    if (state?.phase === 'connected' && state.scenarios && state.ticket) {
      view.scenarios = state.scenarios;
      view.notice = state.notice;
      this.ticket = state.ticket;
    }
    view.title = title;
    view.detail = detail;
    view.canStart = this.ready && !this.busy && !this.generation;
    view.canStop = !this.busy && !!this.generation;
    this.update(view);
  }

  show(): void {
    this.visible = true;
    this.invalidate();
    this.render('正在核对会话');
    if (!this.ready || this.busy) return;
    if (!this.generation) {
      this.render('未连接');
      return;
    }
    if (this.stopping) this.verifyStop();
    else this.query();
  }

  hide(): void {
    this.visible = false;
    this.invalidate();
    this.render('正在核对会话');
  }

  close(): void {
    this.disposed = true;
    this.hide();
    this.bus.close();
  }

  private invalidate(): void {
    this.pending = '';
    clearTimeout(this.deadline);
    clearTimeout(this.check);
  }

  select(index: number): void {
    if (!this.ticket || !this.visible || this.busy || this.disposed) return;
    this.invalidate();
    this.query(index);
    this.render('正在切换场景');
  }

  private query(index?: number): void {
    if (!this.visible || this.disposed || !this.ready || this.busy || !this.generation || this.pending) return;
    clearTimeout(this.check);
    const cmd = command(this.generation);
    if (index !== undefined) {
      cmd.ticket = this.ticket;
      cmd.selection = index;
      cmd.epoch = this.epoch;
    }
    this.pending = cmd.request;
    this.deadline = setTimeout(() => this.missing(cmd.request), 2000);
    this.bus.send(QUERY, JSON.stringify(cmd));
  }

  private receive(raw: string): void {
    if (this.stopping || !this.visible || this.disposed || this.busy || !this.generation) return;
    let state: Snapshot;
    try { state = JSON.parse(raw) as Snapshot; } catch { return; }
    if (!state || state.generation !== this.generation) return;
    // An unsolicited change can only request a fresh read, never set UI state.
    if (state.request === '') {
      this.invalidate();
      this.render('正在核对会话');
      this.query();
      return;
    }
    if (!this.pending || state.request !== this.pending ||
        !Number.isSafeInteger(state.epoch) || state.epoch < this.epoch) return;
    this.invalidate();
    this.epoch = state.epoch;
    let title = '正在连接';
    switch (state.phase) {
      case 'connected': title = '已连接'; break;
      case 'waiting_network': title = '等待网络'; break;
      case 'backoff': title = '正在重试'; break;
      case 'closing': title = '正在断开'; break;
      case 'failed': title = '连接失败'; break;
    }
    const detail = state.phase === 'connected' ?
      state.network + ' · 上行 ' + state.upload + ' B · 下行 ' + state.download + ' B' : '';
    this.render(title, detail, state);
    hilog.info(0, 'XDialIPC', 'snapshot %{public}s #%{public}d', state.phase, state.epoch);
    this.check = setTimeout(() => this.query(), state.phase === 'closing' || state.phase === 'failed' ? 1000 : 10000);
  }

  private async missing(request: string): Promise<void> {
    if (this.pending !== request) return;
    this.render(this.stopping ? '正在断开' : '正在核对会话');
    // A slow process query cannot prove that the extension exited.
    this.deadline = setTimeout(() => this.uncertain(request), 2000);
    try {
      const list = await appManager.getRunningProcessInformation();
      if (this.pending !== request || this.disposed) return;
      if (list.some(p => p.processName === this.bundle) &&
          !list.some(p => p.processName === this.bundle + ':vpn')) {
        const recover = !this.stopping && this.intent.current() === this.generation &&
          this.intent.confirmed(this.generation) && !this.restarted;
        this.intent.clear(this.generation);
        this.generation = '';
        this.stopping = false;
        this.invalidate();
        if (recover) {
          this.restarted = true;
          await this.start(true);
        } else {
          this.render('未连接');
        }
        return;
      }
    } catch {
      // Failed enumeration is inconclusive, just like a timeout.
    }
    this.uncertain(request);
  }

  private uncertain(request: string): void {
    if (this.pending !== request) return;
    this.invalidate();
    if (this.stopping) {
      this.render('断开结果待确认');
      this.check = setTimeout(() => this.verifyStop(), 1500);
    } else {
      this.render('会话状态待确认');
      this.check = setTimeout(() => this.query(), 5000);
    }
  }

  private verifyStop(): void {
    if (!this.stopping || !this.visible || this.disposed || this.busy) return;
    this.invalidate();
    this.pending = command(this.generation).request;
    this.missing(this.pending);
  }

  async start(recover: boolean = false): Promise<void> {
    if (this.disposed || !this.ready || this.busy || this.generation) return;
    if (!recover) this.restarted = false;
    this.busy = true;
    this.invalidate();
    this.epoch = -1;
    this.render(recover ? '正在恢复连接' : '正在连接');
    try {
      this.generation = this.intent.begin();
      await vpnExtension.startVpnExtensionAbility(vpnWant(this.bundle, command(this.generation)));
    } catch {
      if (this.disposed) return;
      this.busy = false;
      try { this.intent.clear(this.generation); this.generation = ''; } catch {}
      this.render('未获得 VPN 授权或启动失败');
      return;
    }
    if (this.disposed) return;
    this.busy = false;
    this.render('正在核对会话');
    this.query();
  }

  async stop(): Promise<void> {
    if (this.disposed || this.busy || !this.generation) return;
    const id = this.generation;
    this.busy = true;
    this.invalidate();
    this.render('正在断开');
    try {
      this.intent.requestStop(id);
      this.stopping = true;
      await vpnExtension.stopVpnExtensionAbility(vpnWant(this.bundle, command(id)));
    } catch {
      // The system may already be tearing down the process. Verify it below.
    }
    if (this.disposed) return;
    this.busy = false;
    if (this.stopping) {
      this.verifyStop();
    } else {
      this.render('断开请求失败');
      this.query();
    }
  }
}
