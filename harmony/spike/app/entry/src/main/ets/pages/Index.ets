import { AutoPick, NetworkWatcher, SwitchGuard, lookupCountry, readSsid } from '../common/AutoScene';
import { bundleManager, common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { vpnExtension } from '@kit.NetworkKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { systemShare } from '@kit.ShareKit';
import { url, util } from '@kit.ArkTS';
import { geoLocationManager } from '@kit.LocationKit';
import { LOCATION_ENABLED, LOCATION_PLACES, LocationMonitor, ScenePlace, canUseLocation, locate, matchPlace,
  readPlaces, requestLocation, validFix, writePlaces } from '../common/LocationScenes';
import { atomicWrite, ProfileView, RoutingChoice, RuleBinding, ScenarioChoice, VPNLine, profileAction, ProfileResource, ProfileRule, readProfile, saveProfile } from '../common/ProfileStore';
import { clearStatus } from '../common/CoreBridge';
import { dataUseIntro, dataUseSections, NoticeSection } from '../common/DataUse';
import { clearPendingReconnect } from '../common/Notices';
import { AUTO_RECONNECT, CONNECT_ON_OPEN, NETWORK_RECONNECT, NOTIFY_DISCONNECT, NOTIFY_SCENARIO, readFlag, readLanguage, writeFlag, writeLanguage, AUTO_SCENE } from '../common/Prefs';

import { ConnectionEvent, ConnectionEventKind, EgressProbeResult, EgressReading, PROBE_PREFIX,
  TIMELINE_PREFIX, probeRequestPath, readProbeRequest, readProbeResult, recentConnectionEvents,
  recordConnection, TimelineWriter } from '../common/ConnectionDiagnostics';
import { beginRequest, endRequest, requested, sessionConnectedAt, sessionState, stopRequest, TrafficSample, trafficPath, vpnWant } from '../common/VpnRecovery';

// Files the reset removes. The sealed profile key and user preferences stay, as on iOS.
const RESET_NAMES: string[] = ['profile.sealed', 'vpn-status.log', 'notice-pending-reconnect', LOCATION_PLACES];
const RESET_PREFIXES: string[] = ['profile.sealed.', 'candidate-', 'vpn-scene-', 'vpn-owner-', 'vpn-traffic-', PROBE_PREFIX, TIMELINE_PREFIX];

class ResourceChoice extends ScenarioChoice { enabled: boolean = false; }
// Username is empty until both credentials are saved, matching the Apple "未登录" state.
class AccountChoice extends ScenarioChoice { user: string = ''; }
class RuleSummary extends ProfileResource { domains: number = 0; cidrs: number = 0; host: string = ''; }
class ResourceRowArgs {
  title: string = '';
  subtitle: string = '';
  icon: Resource | string = $r('sys.symbol.circle');
  tint: Resource = $r('app.color.accent');
  enabled: boolean = true;
  disclosure?: boolean;
}
// @Builder parameters passed by value do not refresh on state changes (for example the
// language), so these builders take one object literal, which ArkTS passes by reference.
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
class ExitArgs { title: string = ''; line: string = ''; rule: string = ''; active: boolean = true; }
class SceneExitEdit { rule: string = ''; line: string = ''; }
class EditorValueArgs { label: string = ''; value: string = ''; picker?: boolean; }
class ResourceDraft {
  id: string = '';
  type: string = '';
  creating: boolean = false;
  enabled: boolean = true;
  name: string = '';
  server: string = '';
  port: string = '';
  username: string = '';
  password: string = '';
  method: string = '';
  url: string = '';
  format: string = 'auto';
  domains: string = '';
  cidrs: string = '';
}
class ResourceField {
  label: string = '';
  value: string = '';
  change: (value: string) => void = () => {};
  type?: InputType;
  multiline?: boolean;
  placeholder?: string;
}
class SceneConditions { ssids: string[] = []; countries: string[] = []; }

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
  @State lineLabels: ProfileResource[] = [];
  @State rules: RuleSummary[] = [];
  @State selected: string = '';
  @State busy: boolean = false;
  @State connectedSeconds: number = -1;
  @State phase: string = '读取中';
  @State notice: string = '';
  @State nameAction: string = '';
  @State draftName: string = '';
  @State sceneView: SceneView | undefined = undefined;
  @State offlineRules: OfflineRule[] = [];
  @State accounts: AccountChoice[] = [];
  @State accountID: string = '';
  @State username: string = '';
  @State password: string = '';
  @State settings: boolean = false;
  @State shortSettings: boolean = false;
  @State connectOnOpen: boolean = false;
  @State diagnostics: boolean = false;
  @State diagnosticsText: string = '';
  @State diagnosticsError: string = '';
  private lastConnectionError: string = '';
  @State egressPending: boolean = false;
  private egressRequest: string = '';
  private egressToken: string = '';
  private egressStarted: number = 0;
  private egressError: string = '';
  private diagnosticsKey: string = '';
  @State commandPending: boolean = false;
  @State settingsGroup: string = '';
  @State resourceGroup: string = '';
  @State resourceDraft: ResourceDraft | undefined = undefined;
  private resourceScroller: Scroller = new Scroller();
  private settingsScroller: Scroller = new Scroller();
  @State lang: string = 'zh';
  @State autoReconnect: boolean = true;
  @State networkReconnect: boolean = true;
  @State notifyDisconnect: boolean = false;
  @State notifyScenario: boolean = false;
  @State notifyHint: string = '';
  @State dataUse: boolean = false;
  @State autoScene: boolean = true;
  @State autoNote: string = '';
  @State locationEnabled: boolean = false;
  @State places: ScenePlace[] = [];
  @State savingPlace: string = '';
  @State locationNotice: string = '';
  @State preciseLocation: boolean = false;
  @State backgroundLocation: boolean = false;
  private locationMonitor: LocationMonitor = new LocationMonitor();
  private pageVisible: boolean = false;
  private locationMatch: string = '';
  private locationExpires: number = 0;
  private locationSurvey: boolean = false;
  private placeSaveRevision: number = 0;
  private backgroundAttempted: boolean = false;
  @State sceneExitEdits: SceneExitEdit[] = [];
  private savedSsids: string = '';
  private savedCountries: string = '';
  @State draftSsids: string = '';
  @State draftCountries: string = '';
  private watcher: NetworkWatcher = new NetworkWatcher();
  private guard: SwitchGuard = new SwitchGuard();
  private surveying: boolean = false;
  private surveyGeneration: number = 0;
  // Bytes per second; negative until two samples exist.
  @State rateUp: number = -1;
  @State rateDown: number = -1;
  private rateAt: number = 0;
  private prevUp: number = 0;
  private prevDown: number = 0;
  @State wide: boolean = false;
  @State homeHeight: number = 760;
  @State homeContentHeight: number = 0;
  @State homeHeaderHeight: number = 44;
  @State homeStatusHeight: number = 88;
  @State homeRoutingHeight: number = 240;
  @State homeNoticeHeight: number = 0;
  @State scenesExpanded: boolean = false;
  private lastDialTap: number = 0;
  private version: string = '';
  private versionCode: string = '';
  private timer: number = -1;
  private generation: number = 0;
  // Geometry shared with the Apple DialLayout, in its 13.2-unit disc.
  private holeStep: number = 2 * Math.asin(3.39 / 9.3) * 180 / Math.PI;
  private lastHole: number = 47.5 + Math.asin((3.39 - 1.1 + 0.6) / 4.65) * 180 / Math.PI;
  private holes: number[] = [5, 4, 3, 2, 1, 0].map((i: number) => this.lastHole + i * this.holeStep);


  onPageShow(): void {
    this.pageVisible = true;
    this.backgroundAttempted = false;
    const dir = this.ctx.filesDir;
    this.loadPreferences();
    this.locationEnabled = readFlag(dir, LOCATION_ENABLED, false);
    this.places = readPlaces(dir);
    this.refreshLocationPermissions();
    if (!AppStorage.get<boolean>('launchPreferenceApplied')) {
      AppStorage.setOrCreate<boolean>('launchPreferenceApplied', true);
      if (this.connectOnOpen && !requested(dir)) {
        this.phase = '未连接';
        this.toggle(true);
      }
    }
    this.refreshChoices().then(() => { this.autoSurvey(); })
      .catch(() => { this.notice = this.tr('无法读取已保存的配置', 'Unable to read the saved configuration'); });
    this.observe(++this.generation);
    this.watcher.start(() => { this.autoSurvey(); });
  }

  private setAutoScene(on: boolean): void {
    this.autoScene = on;
    writeFlag(this.ctx.filesDir, AUTO_SCENE, on);
    this.autoNote = '';
    this.reconcileLocation();
    if (on) {
      this.scenesExpanded = false;
      this.autoSurvey();
    }
  }

  // Pick the scenario for the network we are on: Wi-Fi name first, then the
  // exit country (only while disconnected, see lookupCountry). The decision is
  // the shared Go policy; applying it reuses the manual switch path.
  private async autoSurvey(): Promise<void> {
    const dir = this.ctx.filesDir;
    if (!this.autoScene || this.surveying || this.busy || this.commandPending || this.dataUse ||
      (!this.pageVisible && !this.locationMonitor.activeInBackground())) return;
    const token = requested(dir);
    if (token && !fileIo.accessSync(dir + '/vpn-owner-' + token)) return;
    this.surveying = true;
    const generation = ++this.surveyGeneration;
    try {
      const raw = await readProfile(dir);
      const place = this.locationExpires > Date.now() ? this.locationMatch : '';
      const wifi = readSsid();
      const seen: Record<string, string> = { 'ssid': wifi.ssid, 'country': '' };
      let pick: AutoPick;
      if (place && this.choices.some((choice: RoutingChoice) => choice.id === place)) {
        pick = new AutoPick();
        pick.scenario_id = place;
        pick.reason = 'place';
      } else {
        pick = JSON.parse(await profileAction('auto_pick', raw, JSON.stringify(seen))) as AutoPick;
      }
      let country = '';
      if (!pick.scenario_id && pick.needs_country && !token) {
        country = (await lookupCountry()).code;
        if (generation !== this.surveyGeneration) return;
        if (country) {
          seen['country'] = country;
          pick = JSON.parse(await profileAction('auto_pick', raw, JSON.stringify(seen))) as AutoPick;
        }
      }
      if (generation !== this.surveyGeneration || !this.autoScene) return;
      if (!pick.scenario_id) {
        this.autoNote = wifi.denied ? this.tr('没有读取 Wi-Fi 名称的权限，无法按 Wi-Fi 自动选择。', 'XDial may not read the Wi-Fi name, so it cannot pick by Wi-Fi.') : '';
        return;
      }
      const why = pick.reason === 'place' ? this.tr('已保存地点', 'a saved place') :
        pick.reason === 'wifi' ? this.tr('Wi-Fi「' + wifi.ssid + '」', 'Wi-Fi “' + wifi.ssid + '”') :
        this.tr('网络出口地区（' + country + '）', 'exit region ' + country);
      if (pick.scenario_id === this.selected) {
        this.autoNote = this.tr('已按' + why + '选用当前场景', 'Using this scenario for ' + why);
        return;
      }
      if (!this.guard.allows(pick.scenario_id, !!token, Date.now())) {
        this.autoNote = this.tr('按' + why + '本应换场景，但刚从它换走，先不自动换回，可手动选择。',
          'Based on ' + why + ' another scenario fits, but we just left it, so it is not switched back automatically. Choose it manually if you want.');
        return;
      }
      const from = this.selected;
      await this.selectScene(pick.scenario_id, true);
      if (this.selected === pick.scenario_id) {
        if (token) this.guard.note(from, Date.now());
        this.scenesExpanded = false;
        this.autoNote = this.tr('已按' + why + '自动切换', 'Switched automatically for ' + why);
      }
    } catch (e) {
      // Nothing to decide (no profile yet, bad observation): leave the scenario alone.
    } finally { this.surveying = false; }
  }

  private refreshLocationPermissions(): void {
    this.preciseLocation = canUseLocation(this.ctx);
    this.backgroundLocation = this.preciseLocation && canUseLocation(this.ctx, true);
  }

  private changeLocationEnabled(on: boolean): void {
    try {
      writeFlag(this.ctx.filesDir, LOCATION_ENABLED, on);
      this.locationEnabled = on;
      if (!on) this.cancelSavePlace();
      this.locationNotice = '';
      this.reconcileLocation();
    } catch (e) {
      this.locationNotice = this.tr('无法保存地点场景设置。', 'Could not save location settings.');
    }
  }

  private async allowLocation(background: boolean): Promise<void> {
    try {
      const allowed = await requestLocation(this.ctx, background);
      this.locationNotice = allowed ? '' :
        this.tr('请在系统设置中检查 XDial 的定位权限。', 'Check XDial’s location permission in system settings.');
    } catch (e) {
      this.locationNotice = this.tr('请在系统设置中检查 XDial 的定位权限。', 'Check XDial’s location permission in system settings.');
    } finally {
      this.refreshLocationPermissions();
      this.backgroundAttempted = false;
      this.reconcileLocation();
    }
  }

  private async savePlace(id: string): Promise<void> {
    if (!this.locationEnabled || this.savingPlace) return;
    const revision = ++this.placeSaveRevision;
    this.savingPlace = id;
    this.locationNotice = '';
    try {
      const fix = await locate();
      if (revision !== this.placeSaveRevision || !this.choices.some((item: RoutingChoice) => item.id === id)) return;
      const place = new ScenePlace();
      place.scenarioID = id;
      place.latitude = fix.latitude;
      place.longitude = fix.longitude;
      const places = this.places.filter((item: ScenePlace) => item.scenarioID !== id).concat([place]);
      writePlaces(this.ctx.filesDir, places);
      this.places = places;
      this.reconcileLocation();
      this.acceptLocation(fix);
    } catch (e) {
      if (revision === this.placeSaveRevision) {
        this.locationNotice = this.tr('未能获取精确位置或保存地点，请检查系统定位后重试。', 'Could not get a precise fix or save the place. Check Location Services and try again.');
      }
    } finally {
      if (revision === this.placeSaveRevision) this.savingPlace = '';
    }
  }

  private cancelSavePlace(): void {
    this.placeSaveRevision++;
    this.savingPlace = '';
  }

  private removePlace(id: string): void {
    try {
      const places = this.places.filter((item: ScenePlace) => item.scenarioID !== id);
      writePlaces(this.ctx.filesDir, places);
      this.places = places;
      this.locationNotice = '';
      this.reconcileLocation();
    } catch (e) {
      this.locationNotice = this.tr('无法移除地点，请重试。', 'Could not remove the place. Try again.');
    }
  }

  private eligiblePlaces(): ScenePlace[] {
    return this.places.filter((place: ScenePlace) => this.choices.some((item: RoutingChoice) => item.id === place.scenarioID));
  }

  private acceptLocation(fix: geoLocationManager.Location): void {
    if (!this.locationEnabled || !this.autoScene || this.phase !== '已连接' || !validFix(fix, Date.now())) return;
    const previous = this.locationExpires > Date.now() ? this.locationMatch : '';
    const next = matchPlace(this.eligiblePlaces(), fix, previous);
    this.setLocationMatch(next, fix.timeStamp + 600000);
  }

  private setLocationMatch(id: string, expires: number = 0): void {
    this.locationExpires = id ? expires : 0;
    if (id === this.locationMatch) return;
    this.locationMatch = id;
    this.surveyGeneration++;
    this.locationSurvey = true;
  }

  private reconcileLocation(): void {
    const places = this.eligiblePlaces();
    if (!this.locationEnabled || !this.autoScene || !this.preciseLocation ||
      (this.phase !== '已连接' && this.phase !== '正在恢复') || !places.length ||
      (!this.pageVisible && !this.locationMonitor.activeInBackground())) {
      this.locationMonitor.stop(this.ctx);
      this.backgroundAttempted = false;
      this.setLocationMatch('');
      return;
    }
    if (this.locationExpires <= Date.now() || !places.some((place: ScenePlace) => place.scenarioID === this.locationMatch)) {
      this.setLocationMatch('');
    }
    if (!this.pageVisible || this.phase !== '已连接') return;
    try {
      if (!this.backgroundLocation && this.locationMonitor.activeInBackground()) this.locationMonitor.stop(this.ctx);
      this.locationMonitor.start((fix: geoLocationManager.Location) => { this.acceptLocation(fix); });
      if (this.backgroundLocation && !this.backgroundAttempted) {
        this.backgroundAttempted = true;
        this.locationMonitor.enableBackground(this.ctx, () => { this.reconcileLocation(); }).catch(() => {
          this.locationNotice = this.tr('系统未能启动后台定位。打开 XDial 时仍可按地点匹配。',
            'HarmonyOS could not start background location. Place matching still works while XDial is open.');
        });
      }
    } catch (e) {
      this.setLocationMatch('');
    }
  }

  private loadPreferences(): void {
    const dir = this.ctx.filesDir;
    this.lang = readLanguage(dir);
    this.connectOnOpen = readFlag(dir, CONNECT_ON_OPEN, false);
    this.autoReconnect = readFlag(dir, AUTO_RECONNECT, true);
    this.networkReconnect = readFlag(dir, NETWORK_RECONNECT, true);
    this.notifyDisconnect = readFlag(dir, NOTIFY_DISCONNECT, false);
    this.notifyScenario = readFlag(dir, NOTIFY_SCENARIO, false);
    this.autoScene = readFlag(dir, AUTO_SCENE, true);
  }

  // User-visible text: Chinese or English by the in-app language setting.
  private tr(zh: string, en: string): string {
    return this.lang === 'en' ? en : zh;
  }

  onPageHide(): void {
    this.pageVisible = false;
    this.watcher.stop();
    if (!this.locationMonitor.activeInBackground()) {
      this.surveyGeneration++;
      this.reconcileLocation();
      this.generation++;
      clearTimeout(this.timer);
    }
  }

  aboutToDisappear(): void {
    this.locationMonitor.stop(this.ctx);
    this.cancelSavePlace();
    this.watcher.stop();
    this.generation++;
    this.surveyGeneration++;
    clearTimeout(this.timer);
  }

  private async observe(generation: number): Promise<void> {
    const dir = this.ctx.filesDir;
    const token = requested(dir);
    try {
      const phase = await sessionState(dir, token);
      const current = requested(dir);
      if (generation !== this.generation || this.commandPending || (current !== token && (current || phase !== '未连接'))) return;
      if (phase === '未连接' && this.phase === '正在连接') {
        this.lastConnectionError = 'not-established';
        this.notice = this.diagnosticConnectionError();
      }
      const phaseChanged = this.phase !== phase;
      this.phase = phase;
      if (phaseChanged || (this.locationMatch && this.locationExpires <= Date.now())) this.reconcileLocation();
      if (this.locationSurvey && !this.surveying && !this.busy && !this.commandPending && !this.dataUse) {
        this.locationSurvey = false;
        if (this.pageVisible || this.locationMonitor.activeInBackground()) this.autoSurvey();
      }
      if (phase === '已连接') this.sampleTraffic(dir, token); else this.resetRate();
      if (phase === '已连接') {
        const startedAt = sessionConnectedAt(dir, token);
        this.connectedSeconds = startedAt > 0 ? Math.max(0, Math.floor((Date.now() - startedAt) / 1000)) : -1;
        const scene = dir + '/vpn-scene-' + token;
        if (fileIo.accessSync(scene)) this.selected = fileIo.readTextSync(scene);
      } else {
        this.connectedSeconds = -1;
      }
      if (phaseChanged && phase === '已连接') this.lastConnectionError = '';
      if (this.diagnostics) this.refreshDiagnostics();
    } catch (e) {
      if (generation === this.generation) this.phase = '读取中';
    } finally {
      if (generation === this.generation && (this.pageVisible || this.locationMonitor.activeInBackground())) {
        this.timer = setTimeout(() => this.observe(generation), 750);
      }
    }
  }

  private resetRate(): void {
    this.rateAt = 0;
    this.rateUp = -1;
    this.rateDown = -1;
  }

  // The extension publishes cumulative totals once a second; the rate is their difference.
  private sampleTraffic(dir: string, token: string): void {
    try {
      const sample = JSON.parse(fileIo.readTextSync(trafficPath(dir, token))) as TrafficSample;
      if (sample.at === this.rateAt) return;
      if (this.rateAt > 0 && sample.at > this.rateAt) {
        const seconds = (sample.at - this.rateAt) / 1000;
        // Counters going backwards mean the core restarted; show 0 for that interval.
        this.rateUp = sample.up >= this.prevUp ? (sample.up - this.prevUp) / seconds : 0;
        this.rateDown = sample.down >= this.prevDown ? (sample.down - this.prevDown) / seconds : 0;
      } else {
        this.rateUp = 0;
        this.rateDown = 0;
      }
      this.rateAt = sample.at;
      this.prevUp = sample.up;
      this.prevDown = sample.down;
    } catch (e) {
      this.resetRate();
    }
  }

  private formatRate(value: number): string {
    if (value < 0) return '—';
    const units: string[] = ['B/s', 'KB/s', 'MB/s', 'GB/s', 'TB/s'];
    let scaled = value;
    let unit = 0;
    while (scaled >= 1000 && unit < units.length - 1) { scaled /= 1000; unit++; }
    return scaled.toFixed(1) + ' ' + units[unit];
  }

  private async refreshChoices(): Promise<void> {
    const view = JSON.parse(await readProfile(this.ctx.filesDir)) as ProfileView;
    this.accounts = (view.lines || []).filter((line: VPNLine) => line.enabled && line.type === 'vpn')
      .map((line: VPNLine): AccountChoice => ({ id: line.id, name: line.name,
        user: line.vpn_password ? (line.vpn_username || '').trim() : '' } as AccountChoice));
    this.lineLabels = (view.lines || []).map((line: VPNLine): ProfileResource => ({
      id: line.id, name: line.name || line.type, type: line.type, enabled: line.enabled
    } as ProfileResource));
    this.rules = (view.rule_sets || []).map((rule: ProfileRule): RuleSummary => ({
      id: rule.id, name: rule.name || rule.id, type: rule.type, enabled: rule.enabled,
      domains: rule.domains?.length || 0, cidrs: rule.cidrs?.length || 0, host: this.resourceHost(rule.url)
    } as RuleSummary));
    this.choices = view.scenarios;
    this.selected = view.active_scenario_id;
    this.reconcileLocation();
    await this.refreshOfflineRules();
  }

  private resourceHost(address?: string): string {
    if (!address) return '';
    try { return url.URL.parseURL(address).host; } catch (e) { return ''; }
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
      this.notice = this.tr('已校验并保存离线规则', 'Offline rules validated and saved');
    } catch (e) { this.notice = this.tr('规则导入失败，请检查文件格式及大小（上限 1 MiB）', 'Rule import failed. Check the file format and size (limit 1 MiB).'); }
    finally { this.busy = false; }
  }

  private async importProfile(): Promise<void> {
    const dir = this.ctx.filesDir;
    if (this.busy) return;
    if (requested(dir)) { this.log(this.tr('请先断开 VPN 再导入 Profile', 'Disconnect the VPN before importing a profile')); return; }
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
      this.log(this.tr('已导入 Profile', 'Profile imported'));
    } catch (e) { this.log(this.tr('导入失败，请检查文件格式和场景配置', 'Import failed. Check the file format and scenarios.')); }
    finally { this.busy = false; }
  }

  private setConnectOnOpen(enabled: boolean): void {
    try {
      writeFlag(this.ctx.filesDir, CONNECT_ON_OPEN, enabled);
      this.connectOnOpen = enabled;
    } catch (e) { this.notice = this.tr('无法保存连接设置', 'Unable to save the connection setting'); }
  }

  private setReconnect(name: string, enabled: boolean): void {
    try {
      writeFlag(this.ctx.filesDir, name, enabled);
      if (name === AUTO_RECONNECT) this.autoReconnect = enabled; else this.networkReconnect = enabled;
    } catch (e) { this.notice = this.tr('无法保存连接设置', 'Unable to save the connection setting'); }
  }

  private async setNotify(name: string, enabled: boolean): Promise<void> {
    const dir = this.ctx.filesDir;
    try {
      writeFlag(dir, name, enabled);
    } catch (e) { this.notice = this.tr('无法保存通知设置', 'Unable to save the notification setting'); return; }
    if (name === NOTIFY_DISCONNECT) {
      this.notifyDisconnect = enabled;
      if (!enabled) clearPendingReconnect(dir);
    } else {
      this.notifyScenario = enabled;
    }
    this.notifyHint = '';
    if (!enabled) return;
    try {
      if (!(await notificationManager.isNotificationEnabled())) await notificationManager.requestEnableNotification(this.ctx);
    } catch (e) {
      this.notifyHint = this.tr('请在系统通知设置中允许 XDial 发送通知。', 'Allow XDial in system notification settings.');
    }
  }

  private setLanguage(lang: string): void {
    try {
      writeLanguage(this.ctx.filesDir, lang);
      this.lang = lang;
    } catch (e) { this.notice = this.tr('无法保存语言设置', 'Unable to save the language setting'); }
  }

  private confirmReset(): void {
    if (this.busy || this.commandPending || requested(this.ctx.filesDir)) return;
    this.getUIContext().showAlertDialog({
      title: this.tr('恢复默认配置？', 'Restore the default configuration?'),
      message: this.tr('线路、规则和场景会被清空，当前配置不会保留。', 'Lines, rules and scenarios are cleared. The current configuration is not kept.'),
      primaryButton: { value: this.tr('取消', 'Cancel'), action: () => {} },
      secondaryButton: { value: this.tr('恢复默认', 'Restore Defaults'), action: () => { this.resetConfiguration(); } }
    });
  }

  // A missing sealed profile already means the built-in Direct profile, so reset is a delete.
  private async resetConfiguration(): Promise<void> {
    const dir = this.ctx.filesDir;
    if (this.busy || this.commandPending || requested(dir)) return;
    this.busy = true;
    try {
      for (const name of fileIo.listFileSync(dir)) {
        if (RESET_NAMES.includes(name) || RESET_PREFIXES.some((prefix: string) => name.startsWith(prefix))) {
          fileIo.unlinkSync(dir + '/' + name);
        }
      }
      if (fileIo.accessSync(dir + '/state')) fileIo.rmdirSync(dir + '/state');
      this.sceneView = undefined;
      this.nameAction = '';
      this.places = [];
      await this.refreshChoices();
      this.notice = this.tr('配置已恢复为初始状态。', 'The initial configuration has been restored.');
    } catch (e) { this.notice = this.tr('重置失败，原配置可能仍保留，请重试。', 'Reset failed. Your previous configuration may still be available. Try again.'); }
    finally { this.busy = false; }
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
      this.notice = this.tr('已导出配置', 'Configuration exported');
    } catch (e) { this.notice = this.tr('导出失败，请检查文件位置', 'Export failed. Check the file location.'); }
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
      title: this.tr('切换到「' + this.sceneName(item) + '」？', 'Switch to “' + this.sceneName(item) + '”?'),
      message: this.tr('新场景准备好后接手，正在进行的下载或通话可能会短暂中断。', 'The new scenario takes over once it is ready. Downloads or calls in progress may be briefly interrupted.'),
      primaryButton: { value: this.tr('取消', 'Cancel'), action: () => {} },
      secondaryButton: { value: this.tr('切换', 'Switch'), action: () => {
        if (!this.commandPending && requested(this.ctx.filesDir) === token) this.selectScene(item.id);
      } }
    });
  }

  private async selectScene(id: string, automatic: boolean = false): Promise<void> {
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
      const target = this.choices.find((choice: RoutingChoice) => choice.id === id);
      const targetName = target ? this.sceneName(target) : id;
      if (token) {
        this.log(this.tr('正在切换到「' + targetName + '」…', 'Switching to “' + targetName + '”…'));
        while (requested(dir) === token && fileIo.accessSync(path)) {
          await new Promise<void>((done) => { setTimeout(done, 250); });
        }
        this.notice = '';
      }
      await this.refreshChoices();
      if (!automatic && this.selected === id && this.autoScene) {
        this.autoScene = false;
        writeFlag(dir, AUTO_SCENE, false);
        this.autoNote = '';
        this.reconcileLocation();
      }
      if (this.selected !== id) this.notice = this.tr('未能切换到「' + targetName + '」，已保留原场景', 'Couldn’t switch to “' + targetName + '”. The previous scenario is kept.');
    } catch (e) {
      const reason = (e as Error).message;
      const unsupported = /^当前鸿蒙版本不支持活动线路类型 ([a-z0-9_-]+)$/.exec(reason);
      this.notice = unsupported ? this.tr(reason, 'This HarmonyOS version does not support the active line type ' + unsupported[1]) :
        this.tr('场景暂不可用，请检查配置或连接状态', 'Scenario unavailable. Check the configuration or connection.');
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
    } catch (e) { this.notice = this.tr('无法读取账号', 'Unable to read the account'); }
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
      // The account is already saved; a failed reload only leaves the card stale.
      await this.refreshChoices().catch(() => {});
      this.notice = this.tr('账号已保存，可以连接 VPN', 'Account saved. You can connect now.');
    } catch (e) { this.notice = this.tr('账号保存失败', 'Unable to save the account'); }
    finally { this.busy = false; }
  }

  private closeAccount(): void {
    this.password = '';
    this.username = '';
    this.accountID = '';
  }

  private async showScene(id: string, creating: boolean = false): Promise<void> {
    if (!id || this.busy) return;
    this.busy = true;
    try {
      const raw = await readProfile(this.ctx.filesDir);
      this.sceneView = JSON.parse(await profileAction('scene_view', raw, id)) as SceneView;
      this.sceneExitEdits = [];
      if (creating) {
        this.draftSsids = '';
        this.draftCountries = '';
      } else {
        await this.loadConditions(raw, id);
      }
      this.nameAction = creating ? 'create' : '';
      this.draftName = creating ? '' : this.sceneView.scenario.name;
      this.notice = '';
      if (this.resourceGroup) this.resourceScroller.scrollEdge(Edge.Top);
      else this.settingsScroller.scrollEdge(Edge.Top);
    } catch (e) { this.notice = this.tr('无法读取场景配置', 'Unable to read the scenario configuration'); }
    finally { this.busy = false; }
  }

  private async loadConditions(raw: string, id: string): Promise<void> {
    const found = JSON.parse(await profileAction('scene_conditions', raw, id)) as SceneConditions;
    this.draftSsids = found.ssids.join('\n');
    this.draftCountries = found.countries.join(' ');
    this.savedSsids = this.draftSsids;
    this.savedCountries = this.draftCountries;
  }

  private canSaveScene(): boolean {
    return this.canEditResources() && !!this.sceneView && !!this.draftName.trim();
  }

  private async saveScene(deleting: boolean = false): Promise<void> {
    const dir = this.ctx.filesDir;
    const original = this.sceneView;
    if (!original || !this.canEditResources() || requested(dir) || (!deleting && !this.draftName.trim())) return;
    const creating = this.nameAction === 'create';
    const name = this.draftName.trim();
    const ssids = this.draftSsids;
    const countries = this.draftCountries;
    const exits = this.sceneExitEdits;
    this.busy = true;
    try {
      let next = await readProfile(dir);
      let id = original.scenario.id;
      if (deleting || creating || name !== original.scenario.name) {
        next = await profileAction('scene_edit', next, JSON.stringify({
          action: deleting ? 'delete' : (creating ? 'create' : 'rename'), id: id, name: name,
          line_id: creating ? this.sceneExit('', 'direct') : ''
        }));
        if (creating) {
          const profile = JSON.parse(next) as ProfileView;
          id = profile.scenarios[profile.scenarios.length - 1].id;
        }
      }
      if (!deleting) {
        for (const exit of exits) {
          if (creating && !exit.rule) continue;
          next = await profileAction('scene_edit', next, JSON.stringify({
            action: exit.rule ? (exit.line ? 'bind' : 'unbind') : 'default',
            id: id, rule_id: exit.rule, line_id: exit.line
          }));
        }
        if (creating ? !!(ssids.trim() || countries.trim()) : ssids !== this.savedSsids || countries !== this.savedCountries) {
          next = await profileAction('scene_conditions_edit', next, JSON.stringify({
            id: id, ssids: ssids, countries: countries
          }));
        }
      }
      if (requested(dir)) throw new Error('session started');
      await saveProfile(dir + '/profile.sealed', next);
      this.sceneView = undefined;
      this.sceneExitEdits = [];
      this.nameAction = '';
      if (this.resourceGroup) this.resourceScroller.scrollEdge(Edge.Top);
      await this.refreshChoices().catch(() => {});
      this.notice = deleting ? this.tr('已删除', 'Deleted') : this.tr('已保存', 'Saved');
    } catch (e) {
      this.notice = deleting ? this.tr('无法删除当前场景或仍有自动选择条件的场景', 'Cannot delete the current scenario or one with auto-select conditions.') :
        this.tr('无法保存，请检查场景名称、出口和自动选择条件。', 'Could not save. Check the scenario name, exits and auto-select conditions.');
    } finally {
      this.busy = false;
    }
  }

  private sceneExit(rule: string, fallback: string): string {
    return this.sceneExitEdits.find((edit: SceneExitEdit) => edit.rule === rule)?.line ?? fallback;
  }

  private stageSceneExit(args: ExitArgs, line: string): void {
    const edits = this.sceneExitEdits.filter((edit: SceneExitEdit) => edit.rule !== args.rule);
    if (line !== args.line) edits.push({ rule: args.rule, line: line });
    this.sceneExitEdits = edits;
  }

  private sceneExitOptions(args: ExitArgs): MenuElement[] {
    const rule = this.sceneView?.rules.find((item: ResourceChoice) => item.id === args.rule);
    const options = (this.sceneView?.lines || []).filter((item: ResourceChoice) => {
      if (args.rule && !rule?.enabled) return false;
      const line = this.lineLabels.find((candidate: ProfileResource) => candidate.id === item.id);
      return item.enabled && (item.id === 'direct' || line?.type === 'vpn' || line?.type === 'shadowsocks');
    }).map((item: ResourceChoice): MenuElement => ({
      value: this.nameFor(this.sceneView?.lines || [], item.id),
      action: () => { this.stageSceneExit(args, item.id); }
    }));
    if (args.rule) {
      options.unshift({ value: this.tr('跟随默认', 'Use Default'), action: () => { this.stageSceneExit(args, ''); } });
    }
    return options;
  }

  private protectedRule(id: string): boolean {
    return id === 'xdial-connectivity-direct' || id === 'xdial-connectivity-anyconnect';
  }

  private nameFor(items: ResourceChoice[], id: string): string {
    const item = items.find((entry: ResourceChoice) => entry.id === id);
    if (id === 'direct' && (!item?.name || item.name === 'direct')) return this.tr('直连', 'Direct');
    return (item?.name || id) + (item && !item.enabled ? this.tr('（已停用）', ' (disabled)') : '');
  }

  @Builder
  exitRow(args: ExitArgs) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 8 }) {
        if (this.protectedRule(args.rule)) {
          SymbolGlyph($r('sys.symbol.lock_shield_fill')).fontSize(16)
            .fontColor([$r('app.color.accent')]).accessibilityLevel('no')
        }
        Text(args.title).fontSize(16).fontColor($r('app.color.ink')).layoutWeight(1)
        Text(this.sceneExit(args.rule, args.line) ? this.nameFor(this.sceneView?.lines || [], this.sceneExit(args.rule, args.line)) :
          this.tr('跟随默认', 'Use Default'))
          .fontSize(15).fontColor($r('app.color.ink_secondary')).maxLines(2)
          .constraintSize({ maxWidth: '45%' }).textAlign(TextAlign.End)
        SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(12)
          .fontColor([$r('app.color.ink_secondary')]).accessibilityLevel('no')
      }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
    }.width('100%').padding(0).backgroundColor(Color.Transparent).enabled(this.canEditResources() && args.active)
      .bindMenu(this.sceneExitOptions(args))
  }

  onBackPress(): boolean {
    if (this.accountID) { if (!this.busy) this.closeAccount(); return true; }
    if (this.busy && this.settings) return true;
    if (this.resourceGroup) { this.backFromResources(); return true; }
    if (this.sceneView) { this.sceneView = undefined; this.nameAction = ''; this.notice = ''; return true; }
    if (this.dataUse) { this.dataUse = false; return true; }
    if (this.settingsGroup) {
      this.cancelSavePlace();
      this.diagnostics = false;
      this.settingsGroup = '';
      this.notice = '';
      return true;
    }
    if (this.settings) { this.closeSettings(); return true; }
    return false;
  }

  private closeSettings(): void {
    this.cancelSavePlace();
    this.settingsGroup = '';
    this.sceneView = undefined;
    this.diagnostics = false;
    this.dataUse = false;
    this.settings = false;
  }

  private closeResources(): void {
    this.resourceDraft = undefined;
    this.sceneView = undefined;
    this.nameAction = '';
    this.notice = '';
    this.resourceGroup = '';
  }

  private backFromResources(): void {
    if (this.busy) return;
    if (this.resourceDraft || this.sceneView) {
      this.resourceDraft = undefined;
      this.sceneView = undefined;
      this.nameAction = '';
      this.notice = '';
      this.resourceScroller.scrollEdge(Edge.Top);
    } else {
      this.closeResources();
    }
  }

  private dismissResources(action: DismissSheetAction): void {
    if (this.busy) return;
    if (action.reason === DismissReason.PRESS_BACK && (this.resourceDraft || this.sceneView)) {
      this.backFromResources();
      return;
    }
    this.closeResources();
    action.dismiss();
  }

  private canEditResources(): boolean {
    return this.phase === '未连接' && !this.busy && !this.commandPending;
  }

  private async openResourceEditor(id: string = ''): Promise<void> {
    if (!this.canEditResources()) return;
    const draft = new ResourceDraft();
    const lines = this.resourceGroup === 'lines';
    this.notice = '';
    if (!id) {
      draft.id = util.generateRandomUUID();
      draft.creating = true;
      draft.type = lines ? 'vpn' : 'manual';
      draft.enabled = !lines;
      draft.method = 'aes-256-gcm';
      this.resourceDraft = draft;
      this.resourceScroller.scrollEdge(Edge.Top);
      return;
    }
    this.busy = true;
    try {
      const profile = JSON.parse(await readProfile(this.ctx.filesDir)) as ProfileView;
      const line = lines ? (profile.lines || []).find((item: VPNLine) => item.id === id) : undefined;
      const rule = lines ? undefined : (profile.rule_sets || []).find((item: ProfileRule) => item.id === id);
      const item = line || rule;
      if (!item || item.type === 'direct') return;
      draft.id = item.id;
      draft.name = item.name;
      draft.type = item.type;
      draft.enabled = item.enabled;
      if (line) {
        draft.server = (line.type === 'vpn' ? line.vpn_server : line.ss_server) || '';
        draft.username = line.vpn_username || '';
        draft.password = (line.type === 'vpn' ? line.vpn_password : line.ss_password) || '';
        draft.port = line.ss_port ? line.ss_port.toString() : '';
        draft.method = line.ss_method || '';
      }
      if (rule) {
        draft.url = rule.url || '';
        draft.format = rule.format || 'auto';
        draft.domains = (rule.domains || []).join('\n');
        draft.cidrs = (rule.cidrs || []).join('\n');
      }
      this.resourceDraft = draft;
      this.resourceScroller.scrollEdge(Edge.Top);
    } catch (e) {
      this.notice = this.tr('无法读取配置', 'Could not read configuration');
    } finally {
      this.busy = false;
    }
  }

  private async saveResource(deleting: boolean = false): Promise<void> {
    const draft = this.resourceDraft;
    const dir = this.ctx.filesDir;
    if (!draft || !this.canEditDraft() || requested(dir)) return;
    const command = JSON.stringify(draft);
    this.busy = true;
    try {
      const raw = await readProfile(dir);
      const operation = (this.resourceGroup === 'lines' ? 'line_' : 'rule_') + (deleting ? 'delete' : 'edit');
      const next = await profileAction(operation, raw, command);
      if (requested(dir)) throw new Error('session started');
      await saveProfile(dir + '/profile.sealed', next);
      this.resourceDraft = undefined;
      this.resourceScroller.scrollEdge(Edge.Top);
      await this.refreshChoices().catch(() => {});
      this.notice = deleting ? this.tr('已删除', 'Deleted') : this.tr('已保存', 'Saved');
    } catch (e) {
      this.notice = deleting
        ? this.tr('无法删除。请先在场景或配置中解除对此条目的引用。', 'Could not delete. Remove references to this item first.')
        : this.tr('无法保存，请检查名称和配置内容。', 'Could not save. Check the name and configuration.');
    } finally {
      this.busy = false;
    }
  }

  private log(line: string): void { this.notice = line; }

  private async toggle(onOpen: boolean = false): Promise<void> {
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
        const token = beginRequest(dir, onOpen);
        this.phase = '正在连接';
        try {
          clearStatus(dir);
          vpnExtension.startVpnExtensionAbility(vpnWant(this.ctx.applicationInfo.name, token)).catch(() => {
            if (requested(dir) !== token) return;
            endRequest(dir, token);
            this.phase = '未连接';
            this.lastConnectionError = 'start-failed';
            recordConnection(dir, TimelineWriter.App, ConnectionEventKind.ConnectFailed);
            this.notice = this.diagnosticConnectionError();
            if (this.diagnostics) this.refreshDiagnostics();
          });
        } catch (e) {
          endRequest(dir, token);
          throw e as Error;
        }
      }
    } catch (e) {
      this.lastConnectionError = active ? 'stop-failed' : 'start-failed';
      if (!active) recordConnection(dir, TimelineWriter.App, ConnectionEventKind.ConnectFailed);
      this.notice = this.diagnosticConnectionError();
      if (this.diagnostics) this.refreshDiagnostics();
    } finally { this.commandPending = false; }
  }

  private sceneName(item: ScenarioChoice): string {
    if (item.name) return item.name;
    return item.id === 's' && !fileIo.accessSync(this.ctx.filesDir + '/profile.sealed') ? this.tr('直连', 'Direct') : item.id;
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
    if (!target) return this.tr('还没有设置出口', 'No exit set yet');
    const count = item.bindings?.length || 0;
    return count ? this.tr(count.toString() + ' 条分流规则，其余走' + target,
      count.toString() + ' routing rules, everything else via ' + target) : this.tr('全部流量走' + target, 'All traffic via ' + target);
  }

  private currentScene(): RoutingChoice | undefined {
    return this.choices.find((choice: RoutingChoice) => choice.id === this.selected);
  }

  private currentSceneName(): string {
    const item = this.currentScene();
    return item ? this.sceneName(item) : '';
  }

  // An unsigned account only blocks the scenario whose exits use that VPN line.
  private sceneNeedsSignIn(): boolean {
    const item = this.currentScene();
    if (!item) return false;
    const used = [item.default_line_id].concat((item.bindings || []).map((b: RuleBinding) => b.line_id || ''));
    return this.accounts.some((account: AccountChoice) => !account.user && used.includes(account.id));
  }

  private statusTitle(): string {
    switch (this.phase) {
      case '正在连接': return this.tr('正在连接…', 'Connecting…');
      case '正在断开': return this.tr('正在断开…', 'Disconnecting…');
      case '正在恢复': return this.tr('正在重连…', 'Reconnecting…');
      case '已连接': return this.tr('已连接', 'Connected');
      case '读取中': return this.tr('读取中', 'Loading…');
      default: return this.sceneNeedsSignIn() ? this.tr('还没登录', 'Not Signed In') : this.tr('未连接', 'Not Connected');
    }
  }

  private statusHint(): string {
    switch (this.phase) {
      case '正在连接': return this.tr('轻点拨盘取消', 'Tap the dial to cancel');
      case '已连接': case '正在恢复': return this.tr('轻点拨盘断开', 'Tap the dial to disconnect');
      case '未连接': {
        if (this.sceneNeedsSignIn()) return this.tr('登录账号后就能连接', 'Sign in to connect');
        const item = this.currentScene();
        if (item && !item.default_line_id && !item.default_subscription_id) return this.tr('当前场景还没设置好', "This scenario isn't ready yet");
        return this.tr('轻点拨盘连接', 'Tap the dial to connect');
      }
      default: return '';
    }
  }

  @Builder
  dial() {
    Stack() {
      ForEach(this.holes, (angle: number) => {
        Circle({ width: this.homeDialSize() / 6, height: this.homeDialSize() / 6 })
          .fill(this.phase === '已连接' ? $r('app.color.dial_face') : $r('app.color.dial_ink'))
          .translate({ x: this.homeDialSize() * 4.65 / 13.2 * Math.cos(angle * Math.PI / 180),
            y: this.homeDialSize() * 4.65 / 13.2 * Math.sin(angle * Math.PI / 180) })
      })
      Rect({ width: this.homeDialSize() * 2.82 / 13.2, height: this.homeDialSize() / 11, radius: this.homeDialSize() / 22 })
        .fill(this.phase === '已连接' ? $r('app.color.dial_face') : $r('app.color.dial_ink')).rotate({ angle: 47.5 })
        .translate({ x: this.homeDialSize() * 0.248, y: this.homeDialSize() * 0.270 })
      Text(this.phase === '读取中' ? '…' : '⏻').fontSize(this.homeDialSize() * 0.15).fontWeight(FontWeight.Bold)
        .fontColor(this.phase === '已连接' ? $r('app.color.dial_face') : $r('app.color.dial_ink'))
        .width(this.homeDialSize() * 4.8 / 13.2).height(this.homeDialSize() * 4.8 / 13.2).textAlign(TextAlign.Center)
        .borderRadius(this.homeDialSize() / 2)
        .backgroundColor(this.phase === '已连接' ? '#33FFFFFF' : $r('app.color.surface_muted'))
    }.width(this.homeDialSize()).height(this.homeDialSize()).borderRadius(this.homeDialSize() / 2)
      .backgroundColor(this.phase === '已连接' ? $r('app.color.success') : $r('app.color.dial_face'))
      .border({ width: 2, color: this.phase === '已连接' ? $r('app.color.success') : $r('app.color.hairline') })
      .accessibilityText(this.phase === '未连接' ? this.tr('连接', 'Connect') : this.phase === '正在连接' ? this.tr('取消连接', 'Cancel connecting') : this.tr('断开', 'Disconnect'))
      .enabled(!this.commandPending && this.phase !== '读取中' && (!this.busy || this.phase !== '未连接'))
      .onClick(() => { this.toggle(); })
  }

  @Builder
  accountCard(item: AccountChoice, settingsCard: boolean = false) {
    Row({ space: 14 }) {
      if (settingsCard) {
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
        Text(item.name || this.tr('VPN 账号', 'VPN Account')).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
        Text(item.user || this.tr('未登录', 'Not signed in')).fontSize(14).fontColor($r('app.color.ink_secondary'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Text('›').fontSize(20).fontColor($r('app.color.ink_secondary'))
    }.width('100%').padding(16).backgroundColor($r('app.color.surface')).borderRadius(22)
      .enabled(!this.busy && !this.commandPending).opacity(!this.busy && !this.commandPending ? 1 : 0.5)
      .accessibilityGroup(true).accessibilityText((item.name || this.tr('VPN 账号', 'VPN Account')) + '，' + (item.user || this.tr('未登录', 'Not signed in')))
      .onClick(() => { this.openAccount(item.id); })
  }

  @Builder
  settingsRow(args: RowArgs) {
    Row({ space: 8 }) {
      if (args.icon) {
        this.settingsIcon(args.icon, $r('app.color.accent'))
      } else if (args.glyph) {
        this.settingsGlyph(args.glyph)
      }
      Text(args.title).fontColor($r('app.color.ink')).layoutWeight(1)
      if (!args.hideChevron) {
        Text('›').fontSize(20).fontColor($r('app.color.ink_secondary')).accessibilityLevel('no')
      }
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .backgroundColor($r('app.color.surface')).borderRadius(12).enabled(args.active).opacity(args.active ? 1 : 0.5)
      .accessibilityGroup(true).accessibilityText(args.title).onClick(args.action)
  }

  @Builder
  settingsGlyph(glyph: string) {
    Text(glyph).width(28).textAlign(TextAlign.Center).fontSize(20)
      .fontColor($r('app.color.accent')).accessibilityLevel('no')
  }

  @Builder
  settingsIcon(icon: Resource, tint: Resource) {
    Row() {
      SymbolGlyph(icon).fontSize(20).fontColor([tint]).accessibilityLevel('no')
    }.width(28).justifyContent(FlexAlign.Center)
  }

  @Builder
  settingsHeading(title: string) {
    Text(title).fontSize(this.wide ? 16 : 14)
      .fontWeight(this.wide ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.wide ? $r('app.color.ink') : $r('app.color.ink_secondary'))
      .padding({ left: this.wide ? 0 : 12 })
  }

  @Builder
  settingsDivider() {
    Divider().margin({ left: this.wide ? 0 : 16, right: this.wide ? 0 : 16 })
  }

  @Builder
  footnote(args: NoteArgs) {
    Text(args.text).fontSize(13).fontColor($r('app.color.ink_secondary')).padding({ left: 4, right: 4 })
  }

  @Builder
  toggleRow(args: ToggleArgs) {
    Row() {
      Text(args.title).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: args.on })
        .selectedColor(this.wide ? $r('sys.color.ohos_id_color_emphasize') : $r('app.color.accent'))
        .accessibilityText(args.title).onChange(args.change)
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
  }

  @Builder
  dangerRow(args: RowArgs) {
    Row({ space: 8 }) {
      if (args.glyph) { this.settingsGlyph(args.glyph) }
      Text(args.title).fontColor($r('app.color.danger')).layoutWeight(1)
    }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .enabled(args.active).opacity(args.active ? 1 : 0.5).accessibilityGroup(true).accessibilityText(args.title)
      .onClick(args.action)
  }

  @Builder
  speedRow() {
    if (this.phase === '已连接') {
      Row({ space: 14 }) {
        Text('↓ ' + this.formatRate(this.rateDown)).fontSize(14).fontColor($r('app.color.ink_secondary'))
        Text('↑ ' + this.formatRate(this.rateUp)).fontSize(14).fontColor($r('app.color.ink_secondary'))
      }.padding({ left: 14, right: 14, top: 6, bottom: 6 }).borderRadius(16).backgroundColor($r('app.color.surface_muted'))
        .accessibilityGroup(true)
        .accessibilityText(this.tr('下载 ' + this.formatRate(this.rateDown) + '，上传 ' + this.formatRate(this.rateUp),
          'Download ' + this.formatRate(this.rateDown) + ', upload ' + this.formatRate(this.rateUp)))
    }
  }

  @Builder
  settingsContent() {
    Column({ space: 18 }) {
      if (this.accounts.length) {
        Column({ space: 8 }) {
          this.settingsHeading(this.tr('账号', 'Account'))
          ForEach(this.accounts, (item: AccountChoice) => {
            this.accountCard(item, true)
          }, (item: AccountChoice) => item.id + item.user)
        }.alignItems(HorizontalAlign.Start).width('100%')
      }
      Column({ space: 8 }) {
        this.settingsHeading(this.tr('连接', 'Connection'))
        Column() {
          this.toggleRow({ title: this.tr('打开 XDial 后自动连接', 'Connect when XDial opens'), on: this.connectOnOpen, change: (on: boolean) => this.setConnectOnOpen(on) })
          this.settingsDivider()
          this.toggleRow({ title: this.tr('掉线后自动重连', 'Reconnect after a drop'), on: this.autoReconnect, change: (on: boolean) => this.setReconnect(AUTO_RECONNECT, on) })
          this.settingsDivider()
          this.toggleRow({ title: this.tr('换网络后自动连回', 'Reconnect when the network changes'), on: this.networkReconnect, change: (on: boolean) => this.setReconnect(NETWORK_RECONNECT, on) })
          if (!this.wide) {
            this.settingsDivider()
            this.settingsRow({ title: this.tr('地点场景', 'Location Scenarios'), active: !this.busy,
              action: () => { this.openSettingsGroup('location'); } })
            this.settingsDivider()
            Row({ space: 8 }) {
              Text(this.tr('当前状态', 'Current status')).layoutWeight(1)
              Text(this.phase === '未连接' ? this.tr('未连接', 'Not connected') : this.statusTitle())
                .fontColor($r('app.color.ink_secondary'))
            }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
          }
        }.backgroundColor($r('app.color.surface')).borderRadius(this.wide ? 16 : 22)
        this.footnote({ text: this.tr('打开 XDial 时连接一次；手动断开后，切到后台再回来不会重新连接。关闭自动重连后，VPN 进程意外退出或网络中断时不再自动恢复，连接会直接结束。', 'XDial connects once when it opens; after a manual disconnect, returning to it does not reconnect. With the reconnect switches off, an unexpected VPN exit or a network loss ends the connection instead of recovering it.') })
      }.alignItems(HorizontalAlign.Start).width('100%')
      Column({ space: 8 }) {
        this.settingsHeading(this.tr('通知', 'Notifications'))
        Column() {
          this.toggleRow({ title: this.tr('意外断线与重连时通知', 'Notify on unexpected disconnect and reconnect'), on: this.notifyDisconnect, change: (on: boolean) => { this.setNotify(NOTIFY_DISCONNECT, on); } })
          this.settingsDivider()
          this.toggleRow({ title: this.tr('场景切换时通知', 'Notify on scenario change'), on: this.notifyScenario, change: (on: boolean) => { this.setNotify(NOTIFY_SCENARIO, on); } })
        }.backgroundColor($r('app.color.surface')).borderRadius(this.wide ? 16 : 22)
        if (this.notifyHint) { this.footnote({ text: this.notifyHint }) }
      }.alignItems(HorizontalAlign.Start).width('100%')
      Column({ space: 8 }) {
        this.settingsHeading(this.tr('高级', 'Advanced'))
        Column() {
          if (this.wide) {
            this.settingsRow({ title: this.tr('场景出口', 'Scenario Exits'), active: !this.busy && !!this.selected, action: () => { this.showScene(this.selected); } })
          } else {
            this.settingsRow({ title: this.tr('线路与规则', 'Lines & Rules'), icon: $r('sys.symbol.slider_horizontal_2'), active: !this.busy,
              action: () => { this.openSettingsGroup('lines'); } })
          }
          this.settingsDivider()
          this.settingsRow({ title: this.tr('导出配置', 'Export Configuration'), glyph: this.wide ? undefined : '⇧', hideChevron: !this.wide, active: !this.busy, action: () => { this.exportProfile(); } })
          this.settingsDivider()
          this.settingsRow({ title: this.tr('导入配置', 'Import Configuration'), glyph: this.wide ? undefined : '⇩', hideChevron: !this.wide, active: !this.busy && this.phase === '未连接', action: () => { this.importProfile(); } })
        }.backgroundColor($r('app.color.surface')).borderRadius(this.wide ? 16 : 22)
        this.footnote({ text: this.phase === '未连接' ? this.tr('一般不用改。导出的文件不含账号和密码。', 'You rarely need these. Exports never include accounts or passwords.') :
          this.tr('一般不用改。导出的文件不含账号和密码。断开连接后才能导入。', 'You rarely need these. Exports never include accounts or passwords. Disconnect before importing.') })
      }.alignItems(HorizontalAlign.Start).width('100%')
      if (this.wide) { this.resetSettingsSection() }
      Column({ space: 8 }) {
        this.settingsHeading(this.tr('帮助', 'Help'))
        Column() {
          if (!this.wide) {
            this.settingsRow({ title: this.tr('诊断信息', 'Diagnostics'), icon: $r('sys.symbol.stethoscope'), active: !this.busy,
              action: () => { this.openSettingsGroup('diag'); } })
            this.settingsDivider()
          }
          this.settingsRow({ title: this.tr('数据使用说明', 'How XDial Uses Data'), glyph: this.wide ? undefined : '☞',
            hideChevron: !this.wide, active: true, action: () => { this.dataUse = true; } })
          this.settingsDivider()
          if (!this.wide) {
            this.settingsRow({ title: this.tr('隐私政策', 'Privacy Policy'), glyph: '▤', hideChevron: true, active: true,
              action: () => { this.openPrivacyPolicy(); } })
            this.settingsDivider()
          }
          Row({ space: 8 }) {
            if (!this.wide) { this.settingsGlyph('◎') }
            Text(this.tr('语言', 'Language')).fontColor($r('app.color.ink')).layoutWeight(1)
            Text(this.lang === 'en' ? 'English' : '简体中文').fontColor($r('app.color.ink_secondary'))
            Text('›').fontSize(20).fontColor($r('app.color.ink_secondary'))
          }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
            .accessibilityGroup(true).accessibilityText(this.tr('语言', 'Language'))
            .bindMenu([
              { value: '简体中文', action: () => { this.setLanguage('zh'); } } as MenuElement,
              { value: 'English', action: () => { this.setLanguage('en'); } } as MenuElement
            ])
          this.settingsDivider()
          Row({ space: 8 }) {
            if (!this.wide) { this.settingsGlyph('ⓘ') }
            Text(this.tr('版本', 'Version')).fontColor($r('app.color.ink')).layoutWeight(1)
            Text(this.appVersion(!this.wide)).fontColor($r('app.color.ink_secondary'))
          }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 16, right: 16, top: 8, bottom: 8 })
        }.backgroundColor($r('app.color.surface')).borderRadius(this.wide ? 16 : 22)
      }.alignItems(HorizontalAlign.Start).width('100%')
      if (!this.wide) { this.resetSettingsSection() }
      if (this.notice) { Text(this.notice).width('100%') }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  resetSettingsSection() {
    Column({ space: 8 }) {
      Column() {
        this.dangerRow({ title: this.tr('恢复默认配置', 'Restore Default Configuration'), glyph: this.wide ? undefined : '↶', active: !this.busy && !this.commandPending && this.phase === '未连接', action: () => { this.confirmReset(); } })
      }.backgroundColor($r('app.color.surface')).borderRadius(this.wide ? 16 : 22)
      this.footnote({ text: this.tr('恢复默认会清空线路、规则和场景，回到直连。连接期间不可用。', 'Restoring clears lines, rules and scenarios and returns to Direct. Unavailable while connected.') })
    }.alignItems(HorizontalAlign.Start).width('100%')
  }

  private async openPrivacyPolicy(): Promise<void> {
    try { await this.ctx.openLink('https://xindong.github.io/XDial/privacy/'); }
    catch (e) { this.notice = this.tr('无法打开隐私政策', 'Unable to open the privacy policy'); }
  }

  private appVersion(includeBuild: boolean = false): string {
    if (!this.version) {
      try {
        const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
        this.version = info.versionName;
        this.versionCode = info.versionCode.toString();
      } catch (e) { this.version = this.tr('未知', 'Unknown'); }
    }
    return includeBuild && this.versionCode ? this.version + ' (' + this.versionCode + ')' : this.version;
  }

  private diagnosticConnectionError(): string {
    switch (this.lastConnectionError) {
      case 'not-established':
        return this.tr('连接未建立，请检查配置和 VPN 授权', 'The connection was not established. Check your configuration and VPN permission.');
      case 'start-failed':
        return this.tr('连接失败，请检查系统 VPN 授权', 'Connection failed. Check the system VPN permission.');
      case 'stop-failed':
        return this.tr('无法断开 VPN，请重试', 'Unable to disconnect. Try again.');
      default:
        return this.tr('无', 'None');
    }
  }

  private diagnosticReport(probe: EgressProbeResult | undefined, events: ConnectionEvent[]): string {
    // Use the same report for display and sharing. Keep profile names, credentials,
    // server addresses, SSIDs and raw VPN logs out of it.
    const version = this.appVersion(true);
    const status = this.phase === '未连接' ? this.tr('未连接', 'Not Connected') : this.statusTitle();
    const countText = ' ' + this.lineLabels.length + ' / ' + this.rules.length + ' / ' + this.choices.length;
    const counts = this.tr('对象计数（线路／规则／场景）：', 'Object counts (lines / rules / scenes):') + countText;
    const on = this.tr('已开启', 'On');
    const off = this.tr('已关闭', 'Off');
    const sections = [[
      this.tr('XDial 诊断', 'XDial Diagnostics'),
      this.tr('版本：', 'Version: ') + version,
      this.tr('状态：', 'Status: ') + status,
      counts,
      this.tr('出口探针：', 'Egress probe: ') + this.egressSummary(probe),
      this.tr('自动选场景：', 'Automatic scenario: ') + (this.autoScene ? on : off),
      this.tr('最近错误：', 'Last error: ') + this.diagnosticConnectionError()
    ].join('\n'),
    this.tr('打开 XDial 后自动连接：', 'Connect when XDial opens: ') + (this.connectOnOpen ? on : off),
    this.tr('掉线后自动重连：', 'Reconnect after a drop: ') + (this.autoReconnect ? on : off) + '\n' +
      this.tr('换网络后自动连回：', 'Reconnect after network changes: ') + (this.networkReconnect ? on : off),
    this.tr('环境：', 'Environment: ') + [deviceInfo.osFullName || 'HarmonyOS', deviceInfo.deviceType]
      .filter((item: string) => !!item).join(' · ')];
    const line = this.lineLabels.find((item: ProfileResource) => item.id === this.currentScene()?.default_line_id);
    if (line) {
      sections.push(this.tr('所选场景的默认出口：', 'Default exit for selected scenario: ') + this.lineType(line.type));
    }
    if (this.connectedSeconds >= 0) {
      sections.push(this.tr('运行统计：已连接 ', 'Runtime stats: connected for ') + this.connectionDuration());
    }
    sections.push(this.tr('最近连接时间线：', 'Recent connection timeline:') + '\n' +
      (events.length ? events.map((event: ConnectionEvent) =>
        new Date(event.at).toLocaleString(this.lang === 'en' ? 'en-US' : 'zh-CN') + '  ' +
        this.connectionEventLabel(event.kind)).join('\n') : this.tr('暂无连接记录', 'No connection events recorded')));
    return sections.join('\n\n');
  }

  private connectionEventLabel(kind: ConnectionEventKind): string {
    switch (kind) {
      case ConnectionEventKind.Connect: return this.tr('请求连接', 'Connection requested');
      case ConnectionEventKind.ConnectOnOpen: return this.tr('打开应用后自动连接', 'Automatic connection on launch');
      case ConnectionEventKind.Prepare: return this.tr('准备连接配置', 'Preparing connection');
      case ConnectionEventKind.TunnelCreated: return this.tr('系统隧道已建立', 'System tunnel created');
      case ConnectionEventKind.Connected: return this.tr('VPN 已连接', 'VPN connected');
      case ConnectionEventKind.ConnectFailed: return this.tr('连接失败', 'Connection failed');
      case ConnectionEventKind.ConnectTimeout: return this.tr('连接超时', 'Connection timed out');
      case ConnectionEventKind.Disconnect: return this.tr('请求断开', 'Disconnect requested');
      case ConnectionEventKind.Disconnected: return this.tr('VPN 已断开', 'VPN disconnected');
      case ConnectionEventKind.ProcessExited: return this.tr('VPN 进程已退出', 'VPN process exited');
      case ConnectionEventKind.Reconnect: return this.tr('正在重连', 'Reconnecting');
      case ConnectionEventKind.UnderlayLost: return this.tr('基础网络中断', 'Underlying network lost');
      case ConnectionEventKind.UnderlayRestored: return this.tr('基础网络恢复，VPN 已恢复', 'Underlying network and VPN restored');
      case ConnectionEventKind.NetworkChanged: return this.tr('VPN 已适配网络变化', 'VPN adapted to network change');
      case ConnectionEventKind.SceneChanged: return this.tr('场景已切换', 'Scenario switched');
      case ConnectionEventKind.SceneSwitchFailed: return this.tr('场景切换失败', 'Scenario switch failed');
      case ConnectionEventKind.Probe: return this.tr('出口检测已完成', 'Egress probe completed');
      default: return '';
    }
  }

  private egressSummary(probe: EgressProbeResult | undefined): string {
    if (this.phase !== '已连接') return this.tr('连接后可检测', 'Available when connected');
    if (this.egressPending) return this.tr('正在检测当前场景的线路…', 'Checking lines in the active scenario…');
    if (this.egressError) return this.egressError;
    if (!probe) return this.tr('未运行', 'Not run');
    if (probe.unavailable || !probe.readings.length) return this.tr('当前没有可检测的线路', 'No lines available to probe');
    const rows = probe.readings.map((reading: EgressReading) => {
      const line = reading.kind === 'direct' ? this.tr('直连', 'Direct') : this.lineType(reading.kind);
      return line + this.tr('：', ': ') + (reading.address || this.tr('未取得出口地址', 'No egress address')) +
        ' · ' + reading.elapsed_ms + ' ms';
    });
    if (probe.omitted > 0) rows.push(this.tr('另有 ' + probe.omitted + ' 条线路未检测', probe.omitted + ' more lines were not probed'));
    return new Date(probe.at).toLocaleTimeString(this.lang === 'en' ? 'en-US' : 'zh-CN') + '\n' + rows.join('\n');
  }

  private refreshDiagnostics(force: boolean = false): void {
    const dir = this.ctx.filesDir;
    const token = this.phase === '已连接' ? requested(dir) : '';
    const found = readProbeResult(dir, token);
    const probe = found && found.scenario === this.selected ? found : undefined;
    if (this.egressPending) {
      if (probe?.id === this.egressRequest) {
        this.egressPending = false;
      } else if (token !== this.egressToken || readProbeRequest(dir, token) !== this.egressRequest) {
        this.egressPending = false;
        this.egressError = this.tr('连接已变化，请重新检测', 'Connection changed. Run the probe again.');
      } else if (Date.now() - this.egressStarted >= 12000) {
        this.egressPending = false;
        this.egressError = this.tr('检测未完成，请重试', 'Probe did not finish. Try again.');
      }
    }
    const events = recentConnectionEvents(dir).filter((event: ConnectionEvent) => !!this.connectionEventLabel(event.kind));
    const key = JSON.stringify([this.phase, this.selected, this.lastConnectionError, this.egressPending, this.egressError, probe, events]);
    if (force || key !== this.diagnosticsKey) {
      this.diagnosticsKey = key;
      this.diagnosticsText = this.diagnosticReport(probe, events);
    }
  }

  private startEgressProbe(): void {
    if (this.phase !== '已连接' || this.egressPending || this.commandPending) return;
    const dir = this.ctx.filesDir;
    const token = requested(dir);
    if (!token) return;
    try {
      const id = util.generateRandomUUID();
      atomicWrite(probeRequestPath(dir, token), id);
      this.egressRequest = id;
      this.egressToken = token;
      this.egressStarted = Date.now();
      this.egressPending = true;
      this.egressError = '';
    } catch (e) {
      this.egressError = this.tr('无法启动检测', 'Unable to start the probe');
    }
    this.refreshDiagnostics(true);
  }

  private async shareDiagnostics(): Promise<void> {
    this.diagnosticsError = '';
    try {
      const data = new systemShare.SharedData({ utd: 'general.plain-text', content: this.diagnosticsText, title: 'XDial Diagnostics' });
      await new systemShare.ShareController(data).show(this.ctx, {});
    } catch (e) {
      this.diagnosticsError = this.tr('无法打开分享面板', 'Unable to open the share sheet');
    }
  }

  @Builder
  diagnosticsHeader() {
    Row() {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(16)
            .fontColor([$r('app.color.accent')]).accessibilityLevel('no')
          Text(this.tr('设置', 'Settings')).fontSize(15).fontColor($r('app.color.accent'))
        }
      }.width(84).height(44).padding(0).backgroundColor(Color.Transparent)
        .accessibilityText(this.tr('返回设置', 'Back to Settings'))
        .onClick(() => { this.openSettingsGroup('general'); })
      Text(this.tr('诊断信息', 'Diagnostics')).fontSize(18).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.ink')).layoutWeight(1).textAlign(TextAlign.Center)
      Row() {
        Button({ type: ButtonType.Circle }) {
          Shape() {
            Path().commands('M8 8H5v13h14V8h-3 M12 15V3 M7.5 7.5 12 3l4.5 4.5')
              .fill(Color.Transparent).stroke($r('app.color.accent')).strokeWidth('1.6px')
              .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round)
          }.width(23).height(23).viewPort({ width: '24px', height: '24px' }).accessibilityLevel('no')
        }.width(44).height(44).backgroundColor(Color.Transparent)
          .accessibilityText(this.tr('分享诊断', 'Share diagnostics')).onClick(() => { this.shareDiagnostics(); })
      }.width(84).justifyContent(FlexAlign.End)
    }.width('100%').padding({ left: 12, right: 12, top: 8, bottom: 2 })
  }

  @Builder
  diagnosticsBody() {
    Column({ space: 12 }) {
      Button(this.egressPending ? this.tr('正在检测…', 'Checking…') : this.tr('检测出口', 'Check Egress'))
        .type(ButtonType.Capsule).height(40).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.accent')).backgroundColor($r('app.color.surface'))
        .enabled(this.phase === '已连接' && !this.egressPending && !this.commandPending)
        .onClick(() => { this.startEgressProbe(); })
      if (this.diagnosticsError) {
        Text(this.diagnosticsError).fontSize(14).fontColor($r('app.color.danger')).width('100%')
      }
      Text(this.diagnosticsText).fontSize(16).fontColor($r('app.color.ink'))
        .fontFamily('monospace').copyOption(CopyOptions.LocalDevice).width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  locationSettings() {
    Column({ space: 12 }) {
      Column() {
        this.toggleRow({ title: this.tr('按地点切换场景', 'Switch scenarios by location'), on: this.locationEnabled,
          change: (on: boolean) => this.changeLocationEnabled(on) })
      }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(16)
      this.footnote({ text: this.tr('连接 VPN 并开启自动场景后，地点优先于 Wi-Fi 和出口地区。位置仅在本机使用。授权后台定位后，切到后台也可匹配，可能增加耗电。',
        'While VPN and automatic scenarios are on, saved places take priority over Wi-Fi and exit region. Location stays on this device. Allowing background location lets matching continue when the app is in the background and may use more battery.') })
      if (this.locationEnabled) {
        if (!this.preciseLocation) {
          Button(this.tr('允许精确定位', 'Allow precise location')).onClick(() => { this.allowLocation(false); })
        } else {
          if (!this.backgroundLocation) {
            Button(this.tr('允许后台定位', 'Allow background location')).onClick(() => { this.allowLocation(true); })
          }
          if (this.choices.length) {
            Column() {
              ForEach(this.choices, (item: RoutingChoice, index: number) => {
                if (index) { Divider() }
                Row({ space: 12 }) {
                  Text(this.sceneName(item)).layoutWeight(1).fontColor($r('app.color.ink'))
                  if (this.places.some((place: ScenePlace) => place.scenarioID === item.id)) {
                    Button(this.tr('移除地点', 'Remove place')).fontColor($r('app.color.danger'))
                      .backgroundColor($r('app.color.surface_muted')).onClick(() => { this.removePlace(item.id); })
                  } else {
                    Button(this.tr('使用当前位置', 'Use current location')).enabled(!this.savingPlace)
                      .onClick(() => { this.savePlace(item.id); })
                  }
                }.width('100%').padding(12)
              }, (item: RoutingChoice) => item.id)
            }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(16)
            this.footnote({ text: this.tr('每个场景可登记一个地点，半径 300 米。', 'Save one place per scenario, with a radius of 300 metres.') })
          }
          if (this.savingPlace) {
            Row({ space: 8 }) {
              LoadingProgress().width(24).height(24)
              Text(this.tr('正在获取精确位置…', 'Waiting for an accurate location…')).layoutWeight(1)
              Button(this.tr('取消', 'Cancel')).onClick(() => { this.cancelSavePlace(); })
            }.width('100%')
          }
        }
        if (this.locationNotice) { this.footnote({ text: this.locationNotice }) }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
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
      if (this.lineLabels.length) {
        Column() {
          ForEach(this.lineLabels, (line: ProfileResource, index: number) => {
            if (index) { Divider().margin({ left: 50, right: 16 }) }
            if (line.type !== 'direct') {
              Button({ type: ButtonType.Normal }) {
                this.resourceRow({ title: line.name, subtitle: this.lineType(line.type), icon: this.lineIcon(line.type),
                  tint: line.type === 'tailscale' ? $r('app.color.warning') : $r('app.color.accent'),
                  enabled: line.enabled, disclosure: true })
              }.width('100%').padding(0).backgroundColor(Color.Transparent).enabled(this.canEditResources())
                .onClick(() => { this.openResourceEditor(line.id); })
            } else {
              this.resourceRow({ title: line.type === 'direct' && line.name === 'direct' ? this.tr('直连', 'Direct') : line.name,
                subtitle: this.lineType(line.type), icon: this.lineIcon(line.type),
                tint: $r('app.color.accent'), enabled: line.enabled })
            }
          }, (line: ProfileResource) => JSON.stringify(line))
        }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(22)
      } else {
        this.resourceEmpty($r('sys.symbol.arrowshape_3_triangle_path'), this.tr('暂无线路', 'No lines'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  private ruleSummary(rule: RuleSummary): string {
    if (rule.type === 'url') return rule.host || this.tr('远程规则集', 'Remote rule set');
    return this.tr(rule.domains + ' 个域名 · ' + rule.cidrs + ' 个 CIDR',
      rule.domains + ' domains · ' + rule.cidrs + ' CIDRs');
  }

  @Builder
  rulesSettings() {
    Column({ space: 18 }) {
      if (this.rules.length) {
        Column() {
          ForEach(this.rules, (rule: RuleSummary, index: number) => {
            if (index) { Divider().margin({ left: 50, right: 16 }) }
            Button({ type: ButtonType.Normal }) {
              this.resourceRow({ title: rule.name, subtitle: this.ruleSummary(rule), icon: this.protectedRule(rule.id) ? $r('sys.symbol.lock_shield_fill') :
                  (rule.enabled ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle')),
                tint: this.protectedRule(rule.id) ? $r('app.color.accent') :
                  (rule.enabled ? $r('app.color.success') : $r('app.color.ink_secondary')),
                enabled: rule.enabled, disclosure: true })
            }.width('100%').padding(0).backgroundColor(Color.Transparent).enabled(this.canEditResources())
              .onClick(() => { this.openResourceEditor(rule.id); })
          }, (rule: RuleSummary) => JSON.stringify(rule))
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
              this.settingsRow({ title: rule.name + ' · ' + (rule.state === 'valid' ? this.tr('已缓存', 'Cached') : (rule.state === 'stale' ? this.tr('更新缓存', 'Update cache') : this.tr('导入文件', 'Import file'))), active: !this.busy && this.phase === '未连接', action: () => { this.importOfflineRule(rule); } })
            }, (rule: OfflineRule) => rule.cache_key + rule.state)
          }.backgroundColor($r('app.color.surface')).borderRadius(16)
        }.alignItems(HorizontalAlign.Start).width('100%')
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  scenariosSettings() {
    Column({ space: 12 }) {
      if (this.choices.length) {
        Column() {
          ForEach(this.choices, (item: RoutingChoice, index: number) => {
            if (index) { Divider().margin({ left: 50, right: 16 }) }
            Button({ type: ButtonType.Normal }) {
              this.resourceRow({ title: this.sceneName(item), subtitle: this.routingSummary(item), icon: this.selected === item.id ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'),
                tint: this.selected === item.id ? $r('app.color.success') : $r('app.color.ink_secondary'), enabled: true, disclosure: true })
            }.width('100%').padding(0).backgroundColor(Color.Transparent).enabled(!this.busy)
              .accessibilityDescription(this.selected === item.id ? this.tr('当前场景', 'Current Scenario') : '')
              .onClick(() => { this.showScene(item.id); })
          }, (item: RoutingChoice) => JSON.stringify(item))
        }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(22)
      } else {
        this.resourceEmpty($r('sys.symbol.square_grid_2x2'), this.tr('暂无场景', 'No scenes'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  private unboundRules(): ResourceChoice[] {
    const view = this.sceneView;
    if (!view || (this.nameAction !== 'create' && view.scenario.source_order)) return [];
    return view.rules.filter((rule: ResourceChoice) => !this.protectedRule(rule.id) &&
      (this.nameAction === 'create' || !view.scenario.bindings.some((binding: SceneBinding) => binding.rule_id === rule.id)));
  }

  @Builder
  sceneSettings() {
    if (this.sceneView) {
      Column({ space: 8 }) {
        this.editorHeading({ text: this.tr('基本信息', 'Basics') })
        Column() {
          this.resourceField({ label: this.tr('场景名称', 'Scenario name'), value: this.draftName,
            change: (value: string) => { this.draftName = value; } })
          this.editorDivider()
          this.exitRow({ title: this.tr('默认出口', 'Default Exit'),
            line: this.nameAction === 'create' ? 'direct' : this.sceneView.scenario.line_id, rule: '', active: true })
        }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
        this.editorHeading({ text: this.tr('自动选择', 'Auto Select') })
        Column() {
          this.resourceField({ label: this.tr('Wi-Fi 名称，每行一个', 'Wi-Fi names, one per line'),
            value: this.draftSsids, multiline: true, change: (value: string) => { this.draftSsids = value; } })
          this.editorDivider()
          this.resourceField({ label: this.tr('地区代码', 'Region Codes'), value: this.draftCountries,
            change: (value: string) => { this.draftCountries = value; } })
          this.editorDivider()
          this.editorAction({ title: this.tr('加入当前 Wi-Fi', 'Add Current Wi-Fi'), icon: $r('sys.symbol.wifi'), active: this.canEditResources(),
            action: () => { this.addCurrentSceneWiFi(); } })
        }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
        this.editorNote(this.tr('连上所列 Wi-Fi 或网络出口位于所列地区时自动使用此场景。Wi-Fi 优先。地区使用两位代码，* 表示其他地区。',
          'Use this scenario on the listed Wi-Fi networks or exit regions. Wi-Fi takes priority. Use two-letter region codes, or * for other regions.'))
        if (this.notice) { this.editorNote(this.notice) }

        this.editorHeading({ text: this.tr('分流绑定', 'Rule Bindings') })
        Column() {
          if ((this.nameAction === 'create' || !this.sceneView.scenario.bindings.length) && !this.unboundRules().length) {
            this.editorValue({ label: '', value: this.tr('暂无规则绑定', 'No rule bindings') })
          }
          ForEach(this.nameAction === 'create' ? [] : this.sceneView.scenario.bindings, (binding: SceneBinding, index: number) => {
            if (index > 0) { this.editorDivider() }
            this.exitRow({ title: this.nameFor(this.sceneView?.rules || [], binding.rule_id) +
              (binding.partial ? this.tr('（部分条件）', ' (partial conditions)') : ''), line: binding.line_id, rule: binding.rule_id,
              active: !this.protectedRule(binding.rule_id) })
          }, (binding: SceneBinding) => JSON.stringify(binding))
          ForEach(this.unboundRules(), (rule: ResourceChoice, index: number) => {
            if (index > 0 || (this.nameAction !== 'create' && !!this.sceneView?.scenario.bindings.length)) { this.editorDivider() }
            this.exitRow({ title: this.nameFor(this.sceneView?.rules || [], rule.id), line: '', rule: rule.id, active: rule.enabled })
          }, (rule: ResourceChoice) => JSON.stringify(rule))
        }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
        if (this.nameAction !== 'create' && this.sceneView.scenario.source_order) {
          this.editorNote(this.tr('匹配顺序沿用导入配置', 'Match order follows the imported configuration'))
        }
        if (this.phase !== '未连接') {
          this.editorNote(this.tr('断开连接后才能修改场景。', 'Disconnect to edit this scenario.'))
        } else if (this.nameAction !== 'create') {
          Column() {
            this.editorAction({ title: this.sceneView.scenario.id === this.selected
              ? this.tr('当前场景', 'Current Scenario') : this.tr('设为当前场景', 'Use This Scenario'),
              icon: $r('sys.symbol.checkmark_circle'), active: this.canEditResources() && this.sceneView.scenario.id !== this.selected,
              action: () => { if (this.sceneView) this.selectScene(this.sceneView.scenario.id); } })
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface')).margin({ top: 16 })
          Column() {
            this.editorAction({ title: this.tr('删除场景', 'Delete Scenario'),
              active: this.canEditResources() && this.sceneView.scenario.id !== this.selected,
              action: () => { this.confirmDeleteScene(); } }, true)
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface')).margin({ top: 8 })
        }
      }.alignItems(HorizontalAlign.Start).width('100%')
    }
  }

  private addCurrentSceneWiFi(): void {
    const now = readSsid().ssid;
    if (!now) {
      this.notice = this.tr('当前没有连接 Wi-Fi，或无法读取名称', 'Not on Wi-Fi, or the name cannot be read');
      return;
    }
    if (!this.draftSsids.split('\n').map((line: string) => line.trim()).includes(now)) {
      this.draftSsids = this.draftSsids.trim() ? this.draftSsids.trim() + '\n' + now : now;
    }
  }

  private confirmDeleteScene(): void {
    this.getUIContext().showAlertDialog({ title: this.tr('删除此场景？', 'Delete this scenario?'),
      message: this.tr('保留该场景引用的线路和规则。', 'Lines and rules it refers to are kept.'),
      primaryButton: { value: this.tr('取消', 'Cancel'), action: () => {} },
      secondaryButton: { value: this.tr('删除', 'Delete'), action: () => { this.saveScene(true); } } });
  }

  @Builder
  settingsDetail() {
    if (this.sceneView && !this.resourceGroup) {
      this.sceneSettings()
    } else if (this.settingsGroup === 'location') {
      this.locationSettings()
    } else if (this.dataUse) {
      Column({ space: 20 }) {
        Text(dataUseIntro(this.lang === 'en')).fontColor($r('app.color.ink'))
        ForEach(dataUseSections(this.lang === 'en'), (section: NoticeSection) => {
          Column({ space: 8 }) {
            Text(section.title).fontWeight(FontWeight.Bold)
            ForEach(section.points, (point: string) => {
              Text(point).fontSize(14).fontColor($r('app.color.ink_secondary'))
            }, (point: string) => point)
          }.alignItems(HorizontalAlign.Start).width('100%')
        }, (section: NoticeSection) => section.title)
      }.alignItems(HorizontalAlign.Start).width('100%').padding(20).backgroundColor($r('app.color.surface')).borderRadius(22)
    } else if (this.diagnostics) {
      this.diagnosticsBody()
    } else { this.settingsContent() }
  }

  private shortWindow(): boolean {
    return this.homeHeight < 400;
  }

  private homeTop(): number {
    return this.wide && this.shortWindow() ? 14 : 24;
  }

  private preferredDialSize(): number {
    if (this.wide) {
      return Math.min(240, Math.max(this.shortWindow() ? 150 : 170, this.homeHeight * 0.36));
    }
    return Math.min(216, Math.max(160, this.homeHeight * 0.26));
  }

  private homeDialSize(): number {
    // Leave the original spacing around the other controls and resize only the dial.
    const preferred = this.preferredDialSize();
    const heroPadding = preferred < 200 ? 14 : 40;
    const notice = !this.settings && this.notice ? this.homeNoticeHeight + 12 : 0;
    const routing = this.wide ? 0 : this.homeRoutingHeight + 22;
    const used = this.homeTop() + this.homeHeaderHeight + 12 + heroPadding + this.homeStatusHeight + 18 +
      notice + routing;
    return Math.floor(Math.max(96, Math.min(preferred, this.homeHeight - used - 2)));
  }

  private connectionDuration(): string {
    if (this.connectedSeconds < 0) return '—';
    const hours = Math.floor(this.connectedSeconds / 3600);
    const minutes = Math.floor(this.connectedSeconds / 60) % 60;
    const seconds = (this.connectedSeconds % 60).toString().padStart(2, '0');
    return hours ? hours.toString() + ':' + minutes.toString().padStart(2, '0') + ':' + seconds :
      minutes.toString() + ':' + seconds;
  }

  @Builder
  connectionHero() {
    Column({ space: 18 }) {
      this.dial()
      Column({ space: 18 }) {
        Column({ space: 6 }) {
          Text(this.statusTitle()).fontSize(30).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
          if (this.phase === '已连接') {
            Text(this.connectionDuration()).fontSize(15).fontFeature('tnum on')
              .fontColor($r('app.color.ink_secondary')).textAlign(TextAlign.Center)
          } else {
            Text(this.statusHint() || ' ').fontSize(15).fontColor($r('app.color.ink_secondary')).textAlign(TextAlign.Center)
          }
        }.alignItems(HorizontalAlign.Center)
        this.speedRow()
      }.alignItems(HorizontalAlign.Center)
        .onAreaChange((_old: Area, size: Area) => {
          const height = parseFloat(size.height.toString());
          if (height > 0) this.homeStatusHeight = height;
        })
    }.width('100%')
      .padding({ top: this.preferredDialSize() < 200 ? 10 : 26, bottom: this.preferredDialSize() < 200 ? 4 : 14 })
  }

  @Builder
  routingCard(item: RoutingChoice) {
    Row({ space: 14 }) {
      Text(this.sceneGlyph(item)).width(44).height(44)
        .textAlign(TextAlign.Center).fontSize(18).borderRadius(13)
        .fontColor(this.selected === item.id ? $r('app.color.surface') : $r('app.color.accent'))
        .backgroundColor(this.selected === item.id ? $r('app.color.accent') : $r('app.color.surface_muted'))
      Column({ space: 3 }) {
        Text(this.sceneName(item)).fontWeight(FontWeight.Bold)
        Text(this.routingSummary(item)).fontSize(14).fontColor($r('app.color.ink_secondary'))
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Radio({ value: item.id, group: 'scenario' }).checked(this.selected === item.id)
        .radioStyle({ checkedBackgroundColor: $r('app.color.accent'), uncheckedBorderColor: $r('app.color.hairline'),
          indicatorColor: $r('app.color.surface') }).hitTestBehavior(HitTestMode.None)
    }.width('100%').padding(16)
      .backgroundColor($r('app.color.surface')).borderRadius(22)
      .border({ width: this.selected === item.id ? 1.5 : 0, color: $r('app.color.accent') })
      .enabled(!this.busy && !this.commandPending).onClick(() => { this.chooseScene(item); })
  }

  @Builder
  routingAndAccount() {
    Column({ space: this.wide && this.shortWindow() ? 12 : 22 }) {
      Column({ space: 10 }) {
        if (this.choices.length > 1) {
          Row({ space: 8 }) {
            Text(this.tr('上网方式', 'Routing')).fontSize(15).fontWeight(FontWeight.Bold).layoutWeight(1)
            Text(this.tr('自动', 'Auto')).fontSize(14).fontColor($r('app.color.ink_secondary'))
            Toggle({ type: ToggleType.Switch, isOn: this.autoScene }).accessibilityText(this.tr('按当前网络自动选择场景', 'Choose the scenario automatically for this network'))
              .onChange((on: boolean) => { this.setAutoScene(on); })
          }.width('100%')
        }
        if (this.autoScene && this.choices.length > 1) {
          Column({ space: 8 }) {
            Text(this.tr('当前选择', 'Current selection')).fontSize(12).fontColor($r('app.color.ink_secondary'))
            Text(this.currentSceneName() || this.tr('未选择场景', 'No scenario selected'))
              .fontSize(17).fontWeight(FontWeight.Bold)
            if (this.autoNote) {
              Text(this.autoNote).fontSize(13).fontColor($r('app.color.ink_secondary'))
            }
            Row() {
              Text(this.scenesExpanded ? this.tr('收起场景', 'Hide scenarios') : this.tr('展开场景 · 手动调整', 'Show scenarios · Adjust manually'))
                .fontSize(13).fontWeight(FontWeight.Medium).fontColor($r('app.color.accent'))
              Blank()
              Text(this.scenesExpanded ? '⌃' : '⌄').fontSize(15).fontColor($r('app.color.accent'))
                .accessibilityLevel('no')
            }.width('100%')
          }.width('100%').padding(16)
            .alignItems(HorizontalAlign.Start).backgroundColor($r('app.color.surface')).borderRadius(22)
            .accessibilityGroup(true)
            .accessibilityDescription(this.scenesExpanded ? this.tr('已展开', 'Expanded') : this.tr('已收起', 'Collapsed'))
            .onClick(() => { this.scenesExpanded = !this.scenesExpanded; })
        }
        if (!this.autoScene || this.scenesExpanded || this.choices.length === 1) {
          ForEach(this.choices, (item: RoutingChoice) => {
            this.routingCard(item)
          }, (item: RoutingChoice) => item.id)
        }
      }.width('100%').alignItems(HorizontalAlign.Start)
      if (this.accounts.length) {
        Column({ space: 10 }) {
          Text(this.tr('账号', 'Account')).fontSize(15).fontWeight(FontWeight.Bold)
          ForEach(this.accounts, (item: AccountChoice) => {
            this.accountCard(item)
          }, (item: AccountChoice) => item.id + item.user)
        }.width('100%').alignItems(HorizontalAlign.Start)
      }
    }.width('100%')
      .onAreaChange((_old: Area, size: Area) => {
        const height = parseFloat(size.height.toString());
        if (height > 0) this.homeRoutingHeight = height;
      })
  }

  @Builder
  accountEditor() {
    Column({ space: 14 }) {
      Text(this.accounts.find((item: ScenarioChoice) => item.id === this.accountID)?.name || this.tr('VPN 账号', 'VPN Account')).fontSize(20).fontWeight(FontWeight.Bold)
      if (this.phase !== '未连接') { Text(this.tr('断开连接后才能修改账号。', 'Disconnect to change the account.')).fontSize(14) }
      Text(this.tr('用户名', 'Username')).fontWeight(FontWeight.Medium)
      TextInput({ placeholder: this.tr('用户名', 'Username'), text: this.username }).enabled(this.phase === '未连接' && !this.busy).onChange((v: string) => { this.username = v; })
      Text(this.tr('密码', 'Password')).fontWeight(FontWeight.Medium)
      TextInput({ placeholder: this.tr('密码', 'Password'), text: this.password }).type(InputType.Password).enabled(this.phase === '未连接' && !this.busy)
        .onChange((v: string) => { this.password = v; })
      Text(this.tr('账号和密码仅保存在此设备上。', 'The username and password stay on this device only.')).fontSize(13).fontColor($r('app.color.ink_secondary'))
      Row({ space: 12 }) {
        if (this.wide) { Blank() }
        Button(this.tr('保存账号', 'Save Account')).width(this.wide ? 120 : '100%').enabled(!this.busy && !!this.username.trim() && !!this.password && this.phase === '未连接')
          .onClick(() => { this.saveAccount(); })
      }.width('100%')
      if (this.notice) { Text(this.notice) }
    }.alignItems(HorizontalAlign.Start).width('100%').padding(20).backgroundColor($r('app.color.surface')).borderRadius(22)
  }

  @Builder
  settingsScroll() {
    Scroll(this.settingsScroller) {
      Column() { this.settingsDetail() }.width('100%')
        .padding({ left: this.wide ? 20 : 16, right: this.wide ? 20 : 16, top: 16, bottom: 28 })
    }.width('100%').layoutWeight(1).align(Alignment.Top)
  }

  private isSettingsGroupSelected(group: string): boolean {
    if (!this.wide) return false;
    return group === 'lines' ? !!this.resourceGroup : (this.settingsGroup || 'general') === group;
  }

  @Builder
  settingsCategory(group: string, glyph: string, label: string) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        if (group === 'lines' || group === 'diag') {
          this.settingsIcon(group === 'diag' ? $r('sys.symbol.stethoscope') : $r('sys.symbol.slider_horizontal_2'),
            this.isSettingsGroupSelected(group) ? $r('app.color.surface') : $r('app.color.accent'))
        } else {
          Text(glyph).width(24).textAlign(TextAlign.Center).fontSize(20).accessibilityLevel('no')
        }
        Text(label).layoutWeight(1).fontSize(16)
        if (!this.wide) {
          Text('›').fontSize(20).fontColor($r('app.color.ink_secondary')).accessibilityLevel('no')
        }
      }.width('100%').constraintSize({ minHeight: this.wide && this.shortSettings ? 40 : 48 }).padding({ left: 12, right: 12 })
        .foregroundColor(this.isSettingsGroupSelected(group) ? $r('app.color.surface') : $r('app.color.ink'))
    }.width('100%').padding(0).borderRadius(8)
      .backgroundColor(this.isSettingsGroupSelected(group) ? $r('app.color.accent') : Color.Transparent)
      .accessibilityText(label)
      .accessibilityDescription(this.isSettingsGroupSelected(group) ? this.tr('已选择', 'Selected') : '')
      .enabled(!this.busy).onClick(() => { this.openSettingsGroup(group); })
  }

  private openSettingsGroup(group: string): void {
    if (group === 'lines') {
      this.sceneView = undefined;
      this.notice = '';
      this.resourceGroup = 'lines';
      return;
    }
    this.settingsScroller.scrollEdge(Edge.Top);
    this.cancelSavePlace();
    if (group === 'location') this.refreshLocationPermissions();
    this.sceneView = undefined;
    this.dataUse = false;
    this.diagnostics = group === 'diag';
    if (this.diagnostics) {
      this.diagnosticsError = '';
      if (!this.egressPending) this.egressError = '';
      this.refreshDiagnostics(true);
    }
    this.notice = '';
    this.settingsGroup = group === 'general' ? '' : group;
  }

  @Builder
  settingsGroups() {
    Column({ space: this.wide ? 2 : 8 }) {
      if (!this.wide || !this.shortSettings) {
        Text(this.tr('设置', 'Settings')).fontSize(15).fontColor($r('app.color.ink_secondary'))
          .padding({ left: 12, bottom: 4 })
      }
      Column({ space: this.wide ? 2 : 0 }) {
        this.settingsCategory('general', '⚙', this.tr('通用', 'General'))
        this.settingsCategory('location', '⌖', this.tr('地点场景', 'Location Scenarios'))
        this.settingsCategory('diag', 'ⓘ', this.tr('诊断信息', 'Diagnostics'))
      }.width('100%').borderRadius(16)
        .backgroundColor(this.wide ? Color.Transparent : $r('app.color.surface'))
      Column() {
        this.settingsCategory('lines', '☷', this.tr('线路与规则', 'Lines & Rules'))
      }.width('100%').padding({ top: this.shortSettings ? 6 : 12 })
    }.width('100%').alignItems(HorizontalAlign.Start)
      .padding(this.wide ? (this.shortSettings ? 8 : 14) : 20)
  }

  @Builder
  resourceTab(group: string, label: string) {
    Button(label).type(ButtonType.Normal).height(36).layoutWeight(1).padding(0).borderRadius(8)
      .backgroundColor(this.resourceGroup === group ? $r('app.color.surface') : Color.Transparent)
      .fontColor(this.resourceGroup === group ? $r('app.color.accent') : $r('app.color.ink'))
      .fontWeight(this.resourceGroup === group ? FontWeight.Medium : FontWeight.Normal)
      .accessibilityDescription(this.resourceGroup === group ? this.tr('已选择', 'Selected') : '')
      .enabled(!this.busy).onClick(() => { this.resourceGroup = group;
        this.notice = '';
        this.resourceScroller.scrollEdge(Edge.Top); })
  }

  @Builder
  resourceTabs() {
    Row({ space: 3 }) {
      this.resourceTab('lines', this.tr('线路', 'Lines'))
      this.resourceTab('rules', this.tr('规则', 'Rules'))
      this.resourceTab('scenarios', this.tr('场景', 'Scenes'))
    }.width('100%').padding(3).borderRadius(11).backgroundColor($r('app.color.hairline'))
  }

  private resourceTitle(): string {
    if (this.resourceDraft) {
      if (this.resourceGroup === 'lines') {
        return this.resourceDraft.creating ? this.tr('新建线路', 'New Line') : this.tr('编辑线路', 'Edit Line');
      }
      return this.resourceDraft.creating ? this.tr('新建规则', 'New Rule') : this.tr('编辑规则', 'Edit Rule');
    }
    if (this.sceneView) {
      return this.nameAction === 'create' ? this.tr('新建场景', 'New Scenario') : this.tr('编辑场景', 'Edit Scenario');
    }
    return this.tr('线路与规则', 'Lines & Rules');
  }

  @Builder
  resourceHeader(inSettings: boolean = false) {
    Row() {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(16)
            .fontColor([$r('app.color.accent')]).accessibilityLevel('no')
          Text(inSettings ? this.tr('返回', 'Back') : (this.resourceDraft || this.sceneView ? this.resourceTabTitle() :
            this.tr('设置', 'Settings'))).fontSize(15)
        }.foregroundColor($r('app.color.accent'))
      }.width(84).height(44).padding(0).backgroundColor(Color.Transparent)
        .accessibilityText(this.resourceDraft || this.sceneView ? this.tr('返回列表', 'Back to List') : this.tr('返回设置', 'Back to Settings'))
        .enabled(!this.busy).onClick(() => { if (inSettings) this.onBackPress(); else this.backFromResources(); })
      Text(this.resourceTitle()).fontSize(18).fontWeight(FontWeight.Bold)
        .textAlign(TextAlign.Center).layoutWeight(1).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Row() {
        if (this.resourceDraft || this.sceneView) {
          Button(this.tr('保存', 'Save'))
            .type(ButtonType.Capsule).height(36).fontWeight(FontWeight.Medium)
            .backgroundColor($r('app.color.surface')).fontColor($r('app.color.accent'))
            .enabled(this.resourceDraft ? this.canEditDraft() && !!this.resourceDraft.name.trim() : this.canSaveScene())
            .onClick(() => { if (this.resourceDraft) this.saveResource(); else this.saveScene(); })
        } else {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.plus')).fontSize(24).fontColor([$r('app.color.accent')]).accessibilityLevel('no')
          }.width(44).height(44).backgroundColor(Color.Transparent)
            .accessibilityText(this.resourceGroup === 'lines' ? this.tr('新建线路', 'New Line') :
              (this.resourceGroup === 'rules' ? this.tr('新建规则', 'New Rule') : this.tr('新建场景', 'New Scene')))
            .enabled(this.canEditResources() && (this.resourceGroup !== 'scenarios' || this.choices.length > 0))
            .onClick(() => {
              if (this.resourceGroup === 'scenarios') {
                this.showScene(this.selected || this.choices[0].id, true);
              } else {
                this.openResourceEditor();
              }
            })
        }
      }.width(84).justifyContent(FlexAlign.End)
    }.width('100%')
  }

  private resourceTabTitle(): string {
    switch (this.resourceGroup) {
      case 'lines': return this.tr('线路', 'Lines');
      case 'rules': return this.tr('规则', 'Rules');
      default: return this.tr('场景', 'Scenes');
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
      action: () => { if (this.resourceDraft) this.resourceDraft.type = kind; }
    }));
  }

  private confirmDeleteResource(): void {
    const line = this.resourceGroup === 'lines';
    this.getUIContext().showAlertDialog({
      title: line ? this.tr('删除线路？', 'Delete Line?') : this.tr('删除规则？', 'Delete Rule?'),
      message: this.tr('请先解除场景或配置对此条目的引用。', 'Remove references to this item before deleting it.'),
      primaryButton: { value: this.tr('取消', 'Cancel'), action: () => {} },
      secondaryButton: { value: this.tr('删除', 'Delete'), action: () => { this.saveResource(true); } }
    });
  }

  private canEditDraft(): boolean {
    return this.canEditResources() && !!this.resourceDraft &&
      (this.resourceGroup !== 'rules' || !this.protectedRule(this.resourceDraft.id));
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
      action: () => { if (this.resourceDraft) this.resourceDraft.format = format; }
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
        TextInput({ text: field.value }).type(field.type || InputType.Normal).height(48).layoutWeight(1)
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
          this.resourceField({ label: this.tr('名称', 'Name'), value: this.resourceDraft.name,
            change: (value: string) => { if (this.resourceDraft) this.resourceDraft.name = value; } })
          this.editorDivider()
          if (this.resourceDraft.creating) {
            Button({ type: ButtonType.Normal }) {
              this.editorValue({ label: this.tr('类型', 'Type'), value: this.resourceTypeLabel(this.resourceDraft.type), picker: true })
            }.width('100%').padding(0).backgroundColor(Color.Transparent)
              .enabled(this.canEditResources()).bindMenu(this.resourceTypeOptions())
          } else {
            this.editorValue({ label: this.tr('类型', 'Type'), value: this.resourceTypeLabel(this.resourceDraft.type) })
          }
          this.editorDivider()
          Column() {
            this.toggleRow({ title: this.tr('启用', 'Enabled'), on: this.resourceDraft.enabled,
              change: (enabled: boolean) => { if (this.resourceDraft) this.resourceDraft.enabled = enabled; } })
          }.width('100%').enabled(this.canEditDraft())
        }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
        if (this.resourceDraft.type === 'vpn' || this.resourceDraft.type === 'shadowsocks') {
          this.editorHeading({ text: this.lineType(this.resourceDraft.type) })
          Column() {
            this.resourceField({ label: this.tr('服务器', 'Server'), value: this.resourceDraft.server,
              change: (value: string) => { if (this.resourceDraft) this.resourceDraft.server = value; } })
            this.editorDivider()
            if (this.resourceDraft.type === 'vpn') {
              this.resourceField({ label: this.tr('用户名', 'Username'), value: this.resourceDraft.username,
                change: (value: string) => { if (this.resourceDraft) this.resourceDraft.username = value; } })
            } else {
              this.resourceField({ label: this.tr('端口', 'Port'), value: this.resourceDraft.port, type: InputType.Number,
                change: (value: string) => { if (this.resourceDraft) this.resourceDraft.port = value; } })
              this.editorDivider()
              this.resourceField({ label: this.tr('加密方法', 'Method'), value: this.resourceDraft.method,
                change: (value: string) => { if (this.resourceDraft) this.resourceDraft.method = value; } })
            }
            this.editorDivider()
            this.resourceField({ label: this.tr('密码', 'Password'), value: this.resourceDraft.password, type: InputType.Password,
              change: (value: string) => { if (this.resourceDraft) this.resourceDraft.password = value; } })
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
        } else if (this.resourceDraft.type === 'manual') {
          this.editorHeading({ text: this.tr('域名（每行一个）', 'Domains (one per line)') })
          Column() {
            this.resourceField({ label: this.tr('域名', 'Domains'), placeholder: 'example.com', value: this.resourceDraft.domains,
              multiline: true, change: (value: string) => { if (this.resourceDraft) this.resourceDraft.domains = value; } })
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
          this.editorHeading({ text: this.tr('IP CIDR（每行一个）', 'IP CIDRs (one per line)') })
          Column() {
            this.resourceField({ label: 'IP CIDR', placeholder: '192.0.2.0/24', value: this.resourceDraft.cidrs,
              multiline: true, change: (value: string) => { if (this.resourceDraft) this.resourceDraft.cidrs = value; } })
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
        } else if (this.resourceDraft.type === 'url') {
          this.editorHeading({ text: this.tr('远程规则', 'Remote Rule') })
          Column() {
            this.resourceField({ label: 'URL', value: this.resourceDraft.url,
              change: (value: string) => { if (this.resourceDraft) this.resourceDraft.url = value; } })
            this.editorDivider()
            Button({ type: ButtonType.Normal }) {
              this.editorValue({ label: this.tr('格式', 'Format'), value: this.ruleFormatLabel(this.resourceDraft.format), picker: true })
            }.width('100%').padding(0).backgroundColor(Color.Transparent)
              .enabled(this.canEditDraft()).bindMenu(this.ruleFormatOptions())
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface'))
          this.editorNote(this.tr('请输入 HTTPS 地址。', 'Enter an HTTPS URL.'))
        }
        if (this.resourceGroup === 'rules' && this.protectedRule(this.resourceDraft.id)) {
          this.editorNote(this.tr('连接验收规则由系统管理。', 'The app manages this connection acceptance rule.'))
        } else if (!this.resourceDraft.creating) {
          Column() {
            this.editorAction({
              title: this.resourceGroup === 'lines' ? this.tr('删除线路', 'Delete Line') : this.tr('删除规则', 'Delete Rule'),
              active: this.canEditDraft(), action: () => { this.confirmDeleteResource(); }
            }, true)
          }.width('100%').borderRadius(22).backgroundColor($r('app.color.surface')).margin({ top: 16 })
        }
        if (this.notice) { this.editorNote(this.notice) }
      }.width('100%').alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  resourcePage() {
    Column({ space: 8 }) {
      this.resourceHeader()
      if (!this.resourceDraft && !this.sceneView) {
        this.resourceTabs()
        if (this.notice) { this.editorNote(this.notice) }
      }
      Scroll(this.resourceScroller) {
        Column() {
          if (this.resourceDraft) {
            this.resourceEditor()
          } else if (this.sceneView) {
            this.sceneSettings()
          } else if (this.resourceGroup === 'lines') {
            this.linesSettings()
          } else if (this.resourceGroup === 'rules') {
            this.rulesSettings()
          } else if (this.resourceGroup === 'scenarios') {
            this.scenariosSettings()
          }
        }.width('100%').padding({ top: 8, bottom: 28 })
      }.width('100%').layoutWeight(1).align(Alignment.Top)
    }.width('100%').height('100%').padding({ left: 16, right: 16, top: 8 })
  }

  private settingsTitle(): string {
    if (this.accountID) return this.tr('账号', 'Account');
    if (this.sceneView && !this.resourceGroup) return this.resourceTitle();
    if (this.dataUse) return this.tr('数据使用说明', 'How XDial Uses Data');
    switch (this.settingsGroup) {
      case 'location': return this.tr('地点场景', 'Location Scenarios');
      case 'diag': return this.tr('诊断信息', 'Diagnostics');
      default: return this.tr('设置', 'Settings');
    }
  }

  @Builder
  settingsPage() {
    Row() {
      if (this.wide && !this.accountID) {
        Scroll() { this.settingsGroups() }
          .width('25%').constraintSize({ minWidth: 156, maxWidth: 235 }).height('100%')
          .align(Alignment.Top).backgroundColor($r('app.color.surface_muted'))
        Divider().vertical(true).color($r('app.color.hairline')).height('100%')
      }
      Column() {
        if (this.diagnostics && !this.accountID) {
          this.diagnosticsHeader()
        } else if (this.sceneView && !this.resourceGroup && !this.accountID) {
          Column() { this.resourceHeader(true) }.width('100%').padding({ left: 16, right: 16, top: 8 })
        } else if (!this.wide || this.accountID) {
          Row({ space: 12 }) {
            Text(this.settingsTitle()).fontSize(18).fontWeight(FontWeight.Bold).layoutWeight(1)
              .textAlign(this.accountID ? TextAlign.Start : TextAlign.Center)
            if (this.accountID) {
              Button(this.tr('取消', 'Cancel')).type(ButtonType.Capsule).height(44)
                .backgroundColor($r('app.color.surface')).fontColor($r('app.color.accent'))
                .enabled(!this.busy).onClick(() => { this.closeAccount(); })
            }
          }.width('100%').padding({ left: 20, right: 20, top: 12, bottom: 4 })
        }
        if (this.accountID) {
          Scroll() {
            Column() { this.accountEditor() }
              .width('100%').padding({ left: 20, right: 20, top: 16, bottom: 28 })
          }.width('100%').layoutWeight(1).align(Alignment.Top)
        } else {
          this.settingsScroll()
        }
      }.layoutWeight(1).height('100%')
    }.width('100%').height('100%').alignItems(VerticalAlign.Top)
  }

  @Builder
  homePage() {
    Scroll() {
      Column({ space: 12 }) {
        Row() {
          Text('XDial').fontSize(22).fontWeight(FontWeight.Bold).layoutWeight(1)
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.gearshape')).fontSize(20).fontColor([$r('app.color.accent')])
          }.width(44).height(44).accessibilityText(this.tr('设置', 'Settings'))
            .backgroundColor($r('app.color.surface'))
            .enabled(!this.busy).onClick(() => { this.settings = true; })
        }.width('100%').onAreaChange((_old: Area, size: Area) => {
          const height = parseFloat(size.height.toString());
          if (height > 0) this.homeHeaderHeight = height;
        })
        if (this.wide) {
          Row({ space: 32 }) {
            Column() { this.connectionHero() }.layoutWeight(1)
            Column() { this.routingAndAccount() }.layoutWeight(1)
              .padding({ top: this.shortWindow() ? 10 : 26 })
          }.width('100%').alignItems(VerticalAlign.Top)
        } else {
          Column({ space: 22 }) {
            this.connectionHero()
            this.routingAndAccount()
          }.width('100%')
        }
        if (this.notice) {
          Text(this.notice).width('100%').fontSize(14)
            .onAreaChange((_old: Area, size: Area) => {
              const height = parseFloat(size.height.toString());
              if (height > 0) this.homeNoticeHeight = height;
            })
        }
      }.width('100%').constraintSize({ maxWidth: this.wide ? 1080 : 560 })
        .padding({ left: this.wide ? 32 : 20, right: this.wide ? 32 : 20, top: this.homeTop(), bottom: 28 })
        .onAreaChange((_old: Area, size: Area) => {
          const height = parseFloat(size.height.toString());
          if (height > 0) this.homeContentHeight = height;
        })
    }.width('100%').layoutWeight(1).align(Alignment.Top)
      .enableScrollInteraction(this.homeContentHeight - 28 > this.homeHeight)
      .onAreaChange((_old: Area, size: Area) => {
        const height = parseFloat(size.height.toString());
        if (height > 0) this.homeHeight = height;
      })
  }

  build() {
    Column() {
      if (this.settings || this.accountID) {
        this.settingsPage()
      } else {
        this.homePage()
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.canvas'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
      .onAreaChange((_old: Area, area: Area) => {
        const width = parseFloat(area.width.toString());
        if (width > 0) this.wide = width >= 700;
        const height = parseFloat(area.height.toString());
        if (height > 0) this.shortSettings = height < 430;
      })
      .bindSheet(this.settings && !!this.resourceGroup, this.resourcePage(), {
        height: '96%',
        preferType: SheetType.BOTTOM,
        backgroundColor: $r('app.color.canvas'),
        maskColor: '#66000000',
        showClose: false,
        dragBar: false,
        onWillDismiss: (action: DismissSheetAction) => { this.dismissResources(action); }
      })
  }
}
