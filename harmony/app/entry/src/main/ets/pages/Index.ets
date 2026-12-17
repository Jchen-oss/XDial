import { common } from '@kit.AbilityKit';
import { geoLocationManager } from '@kit.LocationKit';
import { LocationMonitor, ScenePlace, canUseLocation, matchPlace, readPlaces, validFix, locate } from '../LocationScenes';
import { readLanguage } from '../Language';
import { SwitchGuard } from '../Country';
import { survey } from '../Automatic';
import { splitHome } from '../HomeLayout';
import { Preference, readFlag, saveFlag, SpeedMode, readMode } from '../DisplaySettings';
import { networkName } from '../Diagnostics';
import { Account, Choice, Catalog, catalog } from '../Catalog';
import { hasProfile, loadSessionProfile, saveSelection } from '../Profile';
import { SessionHost, ViewState } from '../SessionHost';
import { Monitor, Network } from '../Network';
import { Home } from './Home';
import { Settings, Pane } from './Settings';

@Entry
@Component
struct Index {
  @Provide lang: string = 'zh';
  private ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
  private switchingFrom: string = '';
  private switchingTo: number = 0;
  private guard: SwitchGuard = new SwitchGuard();
  private expiryTimer: number = -1;
  private locationMonitor: LocationMonitor = new LocationMonitor();
  private backgroundAttempted: boolean = false;
  private locationMatch: string = '';
  private locationExpires: number = 0;
  @State locationEnabled: boolean = false;
  @State places: ScenePlace[] = [];

  @State saved: Catalog = new Catalog();
  @State busy: boolean = false;
  @State notice: string = '';
  @State mode: SpeedMode = SpeedMode.Bytes;
  @State launch: boolean = false;
  @State recover: boolean = true;
  @State resourceOpen: boolean = false;
  @State pane: Pane = Pane.Home;
  @State widthVp: number = 390;
  @State heightVp: number = 800;
  @State automatic: boolean = true;
  @State expanded: boolean = false;
  @State autoNote: string = '正在判断所在网络…';
  @State account: Account = new Account();
  private fromHome: boolean = false;
  private surveyTimer: number = -1;
  private surveyRevision: number = 0;
  @State deciding: boolean = false;

  @State net: Network = new Network();
  @State error: string = '';
  @State session: ViewState = new ViewState();
  private monitor: Monitor = new Monitor();
  private host?: SessionHost;
  private dir: string = '';
  private visible: boolean = false;
  private pendingLaunch: boolean = false;
  private revision: number = 0;

  private eligiblePlaces(): ScenePlace[] {
    return this.places.filter((place: ScenePlace) => this.saved.scenarios.some((item: Choice) => item.id === place.scenarioID));
  }

  private acceptLocation(fix: geoLocationManager.Location): void {
    if (!this.locationMonitor.active() || !this.locationEnabled || !this.automatic || !this.session.connected ||
        !canUseLocation(this.ctx) || !validFix(fix, Date.now())) return;
    const previous = this.locationExpires > Date.now() ? this.locationMatch : '';
    const next = matchPlace(this.eligiblePlaces(), fix, previous);
    this.setLocationMatch(next, fix.timeStamp + 600000);
  }

  private setLocationMatch(id: string, expires: number = 0): void {
    this.locationExpires = id ? expires : 0;
    clearTimeout(this.expiryTimer);
    if (id) this.expiryTimer = setTimeout(() => this.setLocationMatch(''), Math.max(0, expires - Date.now()));
    if (id === this.locationMatch) return;
    this.locationMatch = id;
    this.scheduleSurvey();
  }

  private reconcileLocation(): void {
    if (!this.locationEnabled && !this.locationMonitor.active() && !this.locationMatch) return;
    const places = this.eligiblePlaces();
    if (!this.locationEnabled || !this.automatic || !canUseLocation(this.ctx) ||
      (!this.session.connected) || !places.length ||
      (!this.visible && !this.locationMonitor.activeInBackground())) {
      this.locationMonitor.stop(this.ctx);
      this.backgroundAttempted = false;
      this.setLocationMatch('');
      return;
    }
    if (this.locationExpires <= Date.now() || !places.some((place: ScenePlace) => place.scenarioID === this.locationMatch)) {
      this.setLocationMatch('');
    }
    if (!this.visible || !this.session.connected) return;
    try {
      if (!canUseLocation(this.ctx, true) && this.locationMonitor.activeInBackground()) this.locationMonitor.stop(this.ctx);
      if (!this.locationMonitor.active()) {
        this.locationMonitor.start((fix: geoLocationManager.Location) => { this.acceptLocation(fix); });
        locate().then(fix => this.acceptLocation(fix)).catch(() => {});
      }
      if (canUseLocation(this.ctx, true) && !this.backgroundAttempted) {
        this.backgroundAttempted = true;
        this.locationMonitor.enableBackground(this.ctx, () => { this.reconcileLocation(); }).catch(() => {
          this.notice = '后台定位不可用，打开应用时仍可匹配地点';
        });
      }
    } catch {
      this.setLocationMatch('');
    }
  }

  private openAccount(item: Account): void {
    this.pendingLaunch = false;
    this.fromHome = this.pane === Pane.Home;
    this.account = item;
    this.pane = Pane.Account;
  }

  private back(): void {
    if (this.pane === Pane.Resources && this.resourceOpen) {
      this.resourceOpen = false;
      return;
    }
    this.pane = this.pane === Pane.General || (this.pane === Pane.Account && this.fromHome) ? Pane.Home : Pane.General;
  }

  private required(): Account {
    const i = this.saved.scenarios.findIndex(s => s.id === this.saved.selected);
    const id = this.saved.cards[i]?.account;
    return this.saved.accounts.find(a => a.id === id) || new Account();
  }

  private cancelSurvey(): void {
    ++this.surveyRevision;
    clearTimeout(this.surveyTimer);
    this.deciding = false;
  }

  private setAuto(on: boolean): boolean {
    if (this.automatic === on) return true;
    try {
      saveFlag(this.dir, Preference.Automatic, on);
      this.automatic = on;
      this.reconcileLocation();
      this.expanded = false;
      this.scheduleSurvey();
      return true;
    } catch {
      this.notice = '未能保存自动选场景偏好';
      return false;
    }
  }

  private scheduleSurvey(): void {
    this.cancelSurvey();
    if (!this.automatic || (!this.visible && !this.locationMonitor.activeInBackground()) || this.saved.scenarios.length < 2 || this.busy) return;
    if (this.net.index <= 0) {
      this.autoNote = '暂无网络，沿用所选场景';
      return;
    }
    if (!this.session.canStart && !this.session.connected) return;
    this.deciding = true;
    this.autoNote = '正在判断所在网络…';
    const token = this.surveyRevision;
    this.surveyTimer = setTimeout(() => this.decide(token), 650);
  }

  private async decide(token: number): Promise<void> {
    try {
      const place = this.locationExpires > Date.now() && this.locationEnabled && canUseLocation(this.ctx) ?
        this.locationMatch : '';
      const decision = await survey(this.dir, this.net.type === 'wifi', place, this.session.canStart);
      if (token !== this.surveyRevision || this.busy || !this.automatic) return;
      this.autoNote = decision.note;
      const index = this.saved.scenarios.findIndex(s => s.id === decision.id);
      if (index < 0 || index + 1 === (this.session.connected ? this.session.scenarios.selected :
        this.saved.scenarios.findIndex(s => s.id === this.saved.selected) + 1)) return;
      if (this.saved.cards[index]?.account) {
        this.autoNote = '匹配到企业线路，暂时沿用所选场景';
        return;
      }
      if (!this.guard.allows(decision.id, this.session.connected, Date.now())) {
        this.autoNote = '暂不自动切回刚离开的场景，可手动选择';
        return;
      }
      await this.choose(index + 1, true);
    } catch {
      if (token === this.surveyRevision) this.autoNote = '未能识别当前网络，沿用所选场景';
    } finally {
      if (token === this.surveyRevision) {
        this.deciding = false;
        this.tryLaunch();
      }
    }
  }

  onPageShow(): void {
    this.visible = true;
    if (!this.locationMonitor.activeInBackground()) this.host?.show();
    this.reconcileLocation();
    this.scheduleSurvey();
  }

  onPageHide(): void {
    this.visible = false;
    this.cancelSurvey();
    this.reconcileLocation();
    if (!this.locationMonitor.activeInBackground()) this.host?.hide();
  }

  onBackPress(): boolean {
    if (this.pane === Pane.Home) return false;
    if (!this.busy) this.back();
    return true;
  }

  private async refresh(): Promise<void> {
    this.cancelSurvey();
    const revision = ++this.revision;
    this.busy = true;
    try {
      const data = hasProfile(this.dir) ? await catalog(this.dir) : new Catalog();
      if (revision === this.revision) this.saved = data;
    } catch {
      if (revision !== this.revision) return;
      this.saved = new Catalog();
      this.notice = '无法读取配置，请重新导入';
    } finally {
      if (revision === this.revision) {
        this.busy = false;
        this.reconcileLocation();
        this.scheduleSurvey();
        this.tryLaunch();
      }
    }
  }

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext()!;
    this.dir = ctx.filesDir;
    this.lang = readLanguage(this.dir);
    this.places = readPlaces(this.dir);
    try {
      this.locationEnabled = readFlag(this.dir, Preference.Location);
      this.automatic = readFlag(this.dir, Preference.Automatic);
      this.mode = readMode(this.dir);
      this.launch = readFlag(this.dir, Preference.Launch);
      this.recover = readFlag(this.dir, Preference.Recover);
      this.pendingLaunch = this.launch && hasProfile(this.dir);
    } catch {
      this.notice = '无法读取偏好，请在设置中重新选择';
    }
    this.host = new SessionHost(this.dir, ctx.applicationInfo.name, state => {
      const connected = state.connected && !this.session.connected;
      const stopped = state.canStart && !this.session.canStart;
      if (this.switchingTo && !state.switching) {
        if (state.connected && state.scenarios.selected === this.switchingTo && this.switchingFrom) {
          this.guard.note(this.switchingFrom, Date.now());
        }
        this.switchingTo = 0;
        this.switchingFrom = '';
      }
      this.session = state;
      this.reconcileLocation();
      if (state.canStop || state.connected) this.pendingLaunch = false;
      if (stopped && !this.busy) this.refresh();
      else if (connected) this.scheduleSurvey();
      else this.tryLaunch();
    });
    this.host.recoverExtension = this.recover;
    this.refresh();
    this.host.open();
    this.monitor.start((_event, net) => {
      this.net = net;
      this.error = '';
      this.scheduleSurvey();
      this.tryLaunch();
    }, () => { this.cancelSurvey(); this.error = '无法读取网络状态'; });
  }

  aboutToDisappear(): void {
    this.cancelSurvey();
    ++this.revision;
    clearTimeout(this.expiryTimer);
    this.locationMonitor.stop(this.ctx);
    this.host?.close();
    this.monitor.stop();
  }

  private canDial(): boolean {
    return this.session.canStop || (this.session.canStart && this.saved.scenarios.length > 0 &&
      !this.busy && !this.deciding && !this.required().id && !this.error && this.net.index > 0);
  }

  private tryLaunch(): void {
    if (this.pendingLaunch && this.visible && this.session.canStart && this.canDial()) this.dial();
  }

  private dial(): void {
    this.pendingLaunch = false;
    if (!this.canDial()) return;
    this.notice = '';
    if (this.session.canStop) this.host?.stop();
    else this.host?.start();
  }

  private async choose(index: number, automatic: boolean = false): Promise<void> {
    if (this.busy || this.session.switching || (!this.session.canStart && !this.session.connected)) return;
    if (!automatic) {
      this.pendingLaunch = false;
      if (!this.setAuto(false)) return;
    }
    if (this.session.connected && this.saved.cards[index - 1]?.account) {
      this.notice = '当前版本暂不支持切换到企业 VPN';
      return;
    }
    if (this.session.connected) {
      if (automatic) {
        this.switchingFrom = this.saved.scenarios[this.session.scenarios.selected - 1]?.id || '';
        this.switchingTo = index;
      }
      this.host?.select(index);
      return;
    }
    if (!this.session.canStart || index < 1 || index > this.saved.scenarios.length ||
      this.saved.scenarios[index - 1].id === this.saved.selected) return;
    const token = this.surveyRevision;
    this.busy = true;
    try {
      const profile = await loadSessionProfile(this.dir);
      await saveSelection(this.dir, profile.version, index, () => this.session.canStart &&
        (!automatic || (token === this.surveyRevision && this.automatic && this.visible)));
      this.notice = '';
      await this.refresh();
    } catch {
      this.notice = '场景保存失败，请重试';
    } finally {
      this.busy = false;
    }
  }

  private hint(): string {
    if (this.error) return this.error;
    if (this.net.index <= 0) return '暂无默认网络';
    if (this.session.canStart && !this.saved.scenarios.length && !this.busy) return '请先选择直连或导入配置';
    if (this.session.canStart && this.required().id) return this.required().user ?
      '此版本暂不支持企业 VPN 连接' : '请先设置 VPN 账号';
    if (this.session.canStart) return this.deciding ? '正在判断所在网络…' : '轻点拨盘连接';
    return this.session.canStop ? '轻点拨盘取消' : '';
  }

  build() {
    Column() {
      if (this.pane === Pane.Home) {
        Home({ session: this.session, saved: this.saved, wide: splitHome(this.widthVp, this.heightVp),
          widthVp: this.widthVp, heightVp: this.heightVp, automatic: this.automatic, autoNote: this.autoNote,
          expanded: this.expanded, toggle: (on: boolean) => this.setAuto(on), expand: () => this.expanded = !this.expanded,
          account: (item: Account) => this.openAccount(item), required: this.required(), mode: this.mode, hint: this.hint(),
          enabledDial: this.canDial(), busy: this.busy, message: this.notice, dial: () => this.dial(),
          select: (index: number) => this.choose(index), settings: () => {
            this.pendingLaunch = false;
            this.pane = Pane.General;
          } })
      } else {
        Settings({ pane: $pane, places: $places, locationEnabled: $locationEnabled,
          chooseScene: async (id: string) => {
            const index = this.saved.scenarios.findIndex(s => s.id === id);
            if (index >= 0 && this.session.canStart) await this.choose(index + 1);
          },
          probe: () => this.host?.probe(), locationChanged: () => {
            const wasActive = this.locationMonitor.active();
            this.backgroundAttempted = false;
            this.reconcileLocation();
            if (wasActive && this.locationEnabled && this.session.connected && this.automatic && canUseLocation(this.ctx) &&
              this.eligiblePlaces().length) locate().then(fix => this.acceptLocation(fix)).catch(() => {});
          }, resourceOpen: $resourceOpen, mode: $mode, launch: $launch, recover: $recover, busy: $busy, notice: $notice,
          saved: this.saved, session: this.session, wide: this.widthVp >= 700, shortSettings: this.heightVp < 430,
          account: this.account, openAccount: (item: Account) => this.openAccount(item), back: () => this.back(),
          network: this.net.index > 0 ? networkName(this.net.type) : '—',
          reload: () => this.refresh(), recovery: (value: boolean) => {
            if (this.host) this.host.recoverExtension = value;
          } })
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.canvas'))
    .onAreaChange((_, area) => { this.widthVp = Number(area.width); this.heightVp = Number(area.height); })
  }
}
