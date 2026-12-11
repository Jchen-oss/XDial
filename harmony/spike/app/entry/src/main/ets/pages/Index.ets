import { AutoPick, NetworkWatcher, SwitchGuard, lookupCountry, readSsid } from '../common/AutoScene';
import { bundleManager, common } from '@kit.AbilityKit';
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

import { beginRequest, endRequest, requested, sessionConnectedAt, sessionState, stopRequest, TrafficSample, trafficPath, vpnWant } from '../common/VpnRecovery';

// Files the reset removes. The sealed profile key and user preferences stay, as on iOS.
const RESET_NAMES: string[] = ['profile.sealed', 'vpn-status.log', 'notice-pending-reconnect', LOCATION_PLACES];
const RESET_PREFIXES: string[] = ['profile.sealed.', 'candidate-', 'vpn-scene-', 'vpn-owner-', 'vpn-traffic-'];

class ResourceChoice extends ScenarioChoice { enabled: boolean = false; }
// Username is empty until both credentials are saved, matching the Apple "未登录" state.
class AccountChoice extends ScenarioChoice { user: string = ''; }
class RuleSummary extends ProfileResource { domains: number = 0; cidrs: number = 0; host: string = ''; }
class ResourceRowArgs {
  title: string = '';
  subtitle: string = '';
  glyph: string = '';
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
  hideChevron?: boolean;
}
class ToggleArgs { title: string = ''; on: boolean = false; change: (on: boolean) => void = () => {}; }
class NoteArgs { text: string = ''; }
class ExitArgs { title: string = ''; line: string = ''; rule: string = ''; }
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
  @State commandPending: boolean = false;
  @State settingsGroup: string = '';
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
        this.toggle();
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
      if (phase === '未连接' && this.phase === '正在连接') this.notice = this.tr('连接未建立，请检查配置和 VPN 授权', 'The connection was not established. Check your configuration and VPN permission.');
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
      await this.loadConditions(raw, id);
      this.nameAction = creating ? 'create' : '';
      this.draftName = '';
      this.notice = '';
    } catch (e) { this.notice = this.tr('无法读取场景配置', 'Unable to read the scenario configuration'); }
    finally { this.busy = false; }
  }

  private async loadConditions(raw: string, id: string): Promise<void> {
    const found = JSON.parse(await profileAction('scene_conditions', raw, id)) as SceneConditions;
    this.draftSsids = found.ssids.join('\n');
    this.draftCountries = found.countries.join(' ');
  }

  private async saveConditions(): Promise<void> {
    const dir = this.ctx.filesDir;
    if (!this.sceneView || this.busy || requested(dir) || this.commandPending) return;
    const id = this.sceneView.scenario.id;
    this.busy = true;
    let saved = false;
    try {
      const raw = await readProfile(dir);
      const next = await profileAction('scene_conditions_edit', raw, JSON.stringify({ id: id, ssids: this.draftSsids, countries: this.draftCountries }));
      if (requested(dir)) throw new Error('session started');
      await saveProfile(dir + '/profile.sealed', next);
      await this.loadConditions(next, id);
      await this.refreshChoices();
      this.notice = this.tr('已保存', 'Saved');
      saved = true;
    } catch (e) {
      this.notice = this.tr('无法保存：名称或地区代码无效，或已被其他场景使用', 'Could not save: a name or region code is invalid, or already used by another scenario');
    } finally { this.busy = false; }
    if (saved) this.autoSurvey();
  }

  private async editScene(action: string, rule: string = '', line: string = '', name: string = ''): Promise<void> {
    const dir = this.ctx.filesDir;
    if (!this.sceneView || this.busy || requested(dir) || this.commandPending) return;
    const id = this.sceneView.scenario.id;
    this.busy = true;
    try {
      const raw = await readProfile(dir);
      const cmd = JSON.stringify({ action: action, id: id, rule_id: rule, line_id: line, name: name });
      const next = await profileAction('scene_edit', raw, cmd);
      const view = JSON.parse(next) as ProfileView;
      const target = action === 'create' ? view.scenarios[view.scenarios.length - 1].id :
        (action === 'delete' ? view.active_scenario_id : id);
      const updated = JSON.parse(await profileAction('scene_view', next, target)) as SceneView;
      if (requested(dir)) throw new Error('session started');
      await saveProfile(dir + '/profile.sealed', next);
      this.sceneView = updated;
      await this.loadConditions(next, updated.scenario.id);
      this.nameAction = '';
      this.draftName = '';
      await this.refreshChoices();
      this.notice = this.tr('已保存', 'Saved');
    } catch (e) { this.notice = action === 'delete' ? this.tr('无法删除当前场景或仍有自动选择条件的场景', 'Cannot delete the current scenario or one with auto-select conditions.') : this.tr('未能保存场景，请检查名称和出口', 'Could not save the scenario. Check the name and exit.'); }
    finally { this.busy = false; }
  }

  private nameFor(items: ResourceChoice[], id: string): string {
    const item = items.find((entry: ResourceChoice) => entry.id === id);
    return (item?.name || id) + (item && !item.enabled ? this.tr('（已停用）', ' (disabled)') : '');
  }

  @Builder
  exitRow(args: ExitArgs) {
    Row({ space: 8 }) {
      Text(args.title).layoutWeight(1)
      Button(this.nameFor(this.sceneView?.lines || [], args.line)).type(ButtonType.Capsule)
        .enabled(!this.busy && !this.commandPending && this.phase === '未连接')
        .bindMenu((this.sceneView?.lines || []).filter((item: ResourceChoice) => item.enabled)
          .map((item: ResourceChoice): MenuElement => ({ value: item.name || item.id,
            action: () => { this.editScene(args.rule ? 'bind' : 'default', args.rule, item.id); } } as MenuElement)))
    }.width('100%').constraintSize({ minHeight: 54 })
  }

  onBackPress(): boolean {
    if (this.accountID) { if (!this.busy) this.closeAccount(); return true; }
    if (this.busy && this.settings) return true;
    if (this.sceneView) { this.sceneView = undefined; this.notice = ''; return true; }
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
          vpnExtension.startVpnExtensionAbility(vpnWant(this.ctx.applicationInfo.name, token)).catch(() => {
            if (requested(dir) !== token) return;
            endRequest(dir, token);
            this.phase = '未连接';
            this.notice = this.tr('连接失败，请检查系统 VPN 授权', 'Connection failed. Check the system VPN permission.');
          });
        } catch (e) {
          endRequest(dir, token);
          throw e as Error;
        }
      }
    } catch (e) { this.notice = active ? this.tr('无法断开 VPN，请重试', 'Unable to disconnect. Try again.') : this.tr('连接失败，请检查系统 VPN 授权', 'Connection failed. Check the system VPN permission.'); }
    finally { this.commandPending = false; }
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
      if (args.glyph) { this.settingsGlyph(args.glyph) }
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
            this.settingsRow({ title: this.tr('线路与规则', 'Lines & Rules'), glyph: '☷', active: !this.busy,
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
            this.settingsRow({ title: this.tr('诊断信息', 'Diagnostics'), glyph: 'ⓘ', active: !this.busy,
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

  private diagnosticReport(): string {
    const signedIn = this.accounts.filter((a: AccountChoice) => !!a.user).length.toString();
    return ['XDial · HarmonyOS ' + this.appVersion(),
      this.tr('VPN 状态  ', 'VPN status      ') + this.statusTitle(),
      this.tr('当前场景  ', 'Scenario        ') + (this.currentSceneName() || this.tr('未选择', 'None')),
      this.tr('可用场景  ', 'Scenarios       ') + this.choices.length.toString(),
      this.tr('账号      ', 'Accounts        ') + (this.accounts.length ?
        this.tr(signedIn + '/' + this.accounts.length.toString() + ' 已登录',
          signedIn + '/' + this.accounts.length.toString() + ' signed in') : this.tr('无', 'None'))].join('\n');
  }

  private async shareDiagnostics(): Promise<void> {
    try {
      const data = new systemShare.SharedData({ utd: 'general.plain-text', content: this.diagnosticReport(), title: 'XDial Diagnostics' });
      await new systemShare.ShareController(data).show(this.ctx, {});
    } catch (e) { this.notice = this.tr('无法打开分享面板', 'Unable to open the share sheet'); }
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
      Text(args.glyph).width(22).textAlign(TextAlign.Center).fontSize(18)
        .fontColor(args.tint).accessibilityLevel('no')
      Column({ space: 4 }) {
        Text(args.title).fontSize(16).fontColor($r('app.color.ink'))
        if (args.subtitle) { Text(args.subtitle).fontSize(13).fontColor($r('app.color.ink_secondary')) }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (!args.enabled) {
        Text(this.tr('停用', 'Off')).fontSize(13).fontColor($r('app.color.ink_secondary'))
      }
      if (args.disclosure) {
        Text('›').fontSize(20).fontColor($r('app.color.ink_secondary')).accessibilityLevel('no')
      }
    }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .accessibilityGroup(true)
  }

  @Builder
  resourceEmpty(glyph: string, title: string) {
    Column({ space: 12 }) {
      Text(glyph).fontSize(34).fontColor($r('app.color.ink_secondary')).accessibilityLevel('no')
      Text(title).fontSize(18).fontWeight(FontWeight.Bold).fontColor($r('app.color.ink'))
    }.width('100%').constraintSize({ minHeight: 176 }).justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.surface')).borderRadius(22)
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
            if (line.type === 'vpn' && line.enabled) {
              Button({ type: ButtonType.Normal }) {
                this.resourceRow({ title: line.name, subtitle: this.lineType(line.type), glyph: '▦', tint: $r('app.color.accent'),
                  enabled: line.enabled, disclosure: true })
              }.width('100%').padding(0).backgroundColor(Color.Transparent).enabled(!this.busy)
                .onClick(() => { this.openAccount(line.id); })
            } else {
              this.resourceRow({ title: line.type === 'direct' && line.name === 'direct' ? this.tr('直连', 'Direct') : line.name,
                subtitle: this.lineType(line.type), glyph: line.type === 'direct' ? '→' : '◎',
                tint: $r('app.color.accent'), enabled: line.enabled })
            }
          }, (line: ProfileResource) => JSON.stringify(line))
        }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(22)
      } else {
        this.resourceEmpty('⇄', this.tr('暂无线路', 'No lines'))
      }
      if (this.notice) { Text(this.notice).width('100%') }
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
            this.resourceRow({ title: rule.name, subtitle: this.ruleSummary(rule), glyph: rule.enabled ? '●' : '○',
              tint: rule.enabled ? $r('app.color.success') : $r('app.color.ink_secondary'), enabled: rule.enabled })
          }, (rule: RuleSummary) => JSON.stringify(rule))
        }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(22)
      } else {
        this.resourceEmpty('☷', this.tr('暂无规则', 'No rules'))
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
      if (this.notice) { Text(this.notice).width('100%') }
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
              this.resourceRow({ title: this.sceneName(item), subtitle: this.routingSummary(item), glyph: this.sceneGlyph(item),
                tint: $r('app.color.accent'), enabled: true, disclosure: true })
            }.width('100%').padding(0).backgroundColor(Color.Transparent).enabled(!this.busy)
              .onClick(() => { this.showScene(item.id); })
          }, (item: RoutingChoice) => JSON.stringify(item))
        }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(22)
      } else {
        this.resourceEmpty('⊞', this.tr('暂无场景', 'No scenes'))
      }
      if (this.notice) { Text(this.notice).width('100%') }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  settingsDetail() {
    if (this.settingsGroup === 'location') {
      this.locationSettings()
    } else if (this.sceneView) {
      Column({ space: 12 }) {
        Text(this.tr('基本信息', 'Basics')).fontWeight(FontWeight.Bold)
        Button(this.sceneView.scenario.name || this.sceneView.scenario.id).enabled(!this.busy)
          .bindMenu(this.choices.map((item: ScenarioChoice): MenuElement => ({ value: this.sceneName(item),
            action: () => { this.showScene(item.id); } } as MenuElement)))
        if (this.phase === '未连接') {
          if (this.nameAction) {
            TextInput({ placeholder: this.tr('场景名称', 'Scenario name'), text: this.draftName }).maxLength(80)
              .onChange((name: string) => { this.draftName = name; })
            Row({ space: 8 }) {
              Button(this.tr('取消', 'Cancel')).enabled(!this.busy).onClick(() => { this.nameAction = ''; this.draftName = ''; })
              Button(this.nameAction === 'create' ? this.tr('创建场景', 'Create Scenario') : this.tr('保存名称', 'Save Name')).enabled(!this.busy && !!this.draftName.trim())
                .onClick(() => { this.editScene(this.nameAction, '', this.nameAction === 'create' ? 'direct' : '', this.draftName); })
            }
            if (this.nameAction === 'create') { Text(this.tr('新场景默认直连，可在创建后修改出口。', 'A new scenario goes Direct by default; change its exit after creating it.')).fontSize(14) }
          } else {
            Row({ space: 8 }) {
              Button(this.tr('新建场景', 'New Scenario')).onClick(() => { this.draftName = ''; this.nameAction = 'create'; })
              Button(this.tr('修改名称', 'Rename')).onClick(() => { this.draftName = this.sceneView?.scenario.name || ''; this.nameAction = 'rename'; })
            }.enabled(!this.busy)
          }
        }
        this.exitRow({ title: this.tr('默认出口', 'Default Exit'), line: this.sceneView.scenario.line_id, rule: '' })
        Divider()
        Text(this.tr('规则集出口', 'Rule Set Exits')).fontWeight(FontWeight.Bold)
        if (this.sceneView.scenario.source_order) { Text(this.tr('匹配顺序沿用导入配置', 'Match order follows the imported configuration')).fontSize(14) }
        if (!this.sceneView.scenario.bindings.length) { Text(this.tr('暂无规则绑定', 'No rule bindings')).fontColor($r('app.color.ink_secondary')) }
        ForEach(this.sceneView.scenario.bindings, (binding: SceneBinding) => {
          this.exitRow({ title: this.nameFor(this.sceneView?.rules || [], binding.rule_id) +
            (binding.partial ? this.tr('（部分条件）', ' (partial conditions)') : ''), line: binding.line_id, rule: binding.rule_id })
        }, (binding: SceneBinding) => JSON.stringify(binding))
        Divider()
        Text(this.tr('自动选择条件', 'Automatic Selection')).fontWeight(FontWeight.Bold)
        Text(this.tr('连上下面的 Wi-Fi，或网络出口在下面的地区时，自动使用这个场景。Wi-Fi 优先；地区用两位代码，如 CN、JP，* 表示其他地区。',
          'Use this scenario on the Wi-Fi networks below, or when the network exits from the regions below. Wi-Fi wins; regions are two-letter codes such as CN or JP, and * means everywhere else.'))
          .fontSize(14).fontColor($r('app.color.ink_secondary'))
        TextArea({ placeholder: this.tr('Wi-Fi 名称，每行一个', 'Wi-Fi names, one per line'), text: this.draftSsids }).height(96)
          .enabled(this.phase === '未连接' && !this.busy).onChange((value: string) => { this.draftSsids = value; })
        TextInput({ placeholder: this.tr('地区代码，空格或逗号分隔', 'Region codes, separated by spaces or commas'), text: this.draftCountries })
          .enabled(this.phase === '未连接' && !this.busy).onChange((value: string) => { this.draftCountries = value; })
        Row({ space: 8 }) {
          Button(this.tr('加入当前 Wi-Fi', 'Add Current Wi-Fi')).enabled(this.phase === '未连接' && !this.busy)
            .onClick(() => {
              const now = readSsid().ssid;
              if (!now) { this.notice = this.tr('当前没有连接 Wi-Fi，或无法读取名称', 'Not on Wi-Fi, or the name cannot be read'); return; }
              if (!this.draftSsids.split('\n').map((line: string) => line.trim()).includes(now)) {
                this.draftSsids = this.draftSsids.trim() ? this.draftSsids.trim() + '\n' + now : now;
              }
            })
          Button(this.tr('保存条件', 'Save Conditions')).enabled(this.phase === '未连接' && !this.busy).onClick(() => { this.saveConditions(); })
        }
        if (this.phase === '未连接' && !this.nameAction) {
          Button(this.tr('删除此场景', 'Delete This Scenario')).enabled(!this.busy && this.sceneView.scenario.id !== this.selected)
            .onClick(() => {
              this.getUIContext().showAlertDialog({ title: this.tr('删除此场景？', 'Delete this scenario?'), message: this.tr('保留该场景引用的线路和规则。', 'Lines and rules it refers to are kept.'),
                primaryButton: { value: this.tr('取消', 'Cancel'), action: () => {} },
                secondaryButton: { value: this.tr('删除', 'Delete'), action: () => { this.editScene('delete'); } } });
            })
        }
        if (this.phase !== '未连接') { Text(this.tr('断开连接后才能修改出口。', 'Disconnect to change exits.')).fontSize(14) }
        if (this.notice) { Text(this.notice) }
      }.alignItems(HorizontalAlign.Start).width('100%').padding(20).backgroundColor($r('app.color.surface')).borderRadius(22)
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
      Column({ space: 16 }) {
        Button(this.tr('分享诊断', 'Share diagnostics')).type(ButtonType.Capsule)
          .backgroundColor($r('app.color.surface_muted')).fontColor($r('app.color.accent'))
          .onClick(() => { this.shareDiagnostics(); })
        Text(this.diagnosticReport()).fontFamily('monospace').copyOption(CopyOptions.InApp)
        if (this.notice) { Text(this.notice) }
      }.alignItems(HorizontalAlign.Start).width('100%').padding(20).backgroundColor($r('app.color.surface')).borderRadius(22)
    } else if (this.settingsGroup === 'lines') {
      this.linesSettings()
    } else if (this.settingsGroup === 'rules') {
      this.rulesSettings()
    } else if (this.settingsGroup === 'scenarios') {
      this.scenariosSettings()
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

  private isResourceGroup(): boolean {
    return this.settingsGroup === 'lines' || this.settingsGroup === 'rules' || this.settingsGroup === 'scenarios';
  }

  private isSettingsGroupSelected(group: string): boolean {
    if (!this.wide) return false;
    return group === 'lines' ? this.isResourceGroup() : (this.settingsGroup || 'general') === group;
  }

  @Builder
  settingsCategory(group: string, glyph: string, label: string) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 12 }) {
        Text(glyph).width(24).textAlign(TextAlign.Center).fontSize(20).accessibilityLevel('no')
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
    this.settingsScroller.scrollEdge(Edge.Top);
    this.cancelSavePlace();
    if (group === 'location') this.refreshLocationPermissions();
    this.sceneView = undefined;
    this.dataUse = false;
    this.diagnostics = group === 'diag';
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
    Button(label).type(ButtonType.Normal).height(42).layoutWeight(1).padding(0).borderRadius(8)
      .backgroundColor(this.settingsGroup === group ? $r('app.color.surface') : Color.Transparent)
      .fontColor(this.settingsGroup === group ? $r('app.color.accent') : $r('app.color.ink'))
      .accessibilityDescription(this.settingsGroup === group ? this.tr('已选择', 'Selected') : '')
      .enabled(!this.busy).onClick(() => { this.openSettingsGroup(group); })
  }

  @Builder
  resourceTabs() {
    Row({ space: 3 }) {
      this.resourceTab('lines', this.tr('线路', 'Lines'))
      this.resourceTab('rules', this.tr('规则', 'Rules'))
      this.resourceTab('scenarios', this.tr('场景', 'Scenes'))
    }.width('100%').padding(3).borderRadius(11).backgroundColor($r('app.color.surface_muted'))
  }

  private settingsTitle(): string {
    if (this.accountID) return this.tr('账号', 'Account');
    if (this.sceneView) return this.tr('场景出口', 'Scenario Exits');
    if (this.dataUse) return this.tr('数据使用说明', 'How XDial Uses Data');
    switch (this.settingsGroup) {
      case 'location': return this.tr('地点场景', 'Location Scenarios');
      case 'diag': return this.tr('诊断信息', 'Diagnostics');
      case 'lines':
      case 'rules':
      case 'scenarios':
        return this.tr('线路与规则', 'Lines & Rules');
      default: return this.tr('设置', 'Settings');
    }
  }

  private showAddScene(): boolean {
    return this.settingsGroup === 'scenarios' && !this.sceneView && !this.accountID && this.choices.length > 0;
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
        if (!this.wide || this.accountID || this.showAddScene()) {
          Row({ space: 12 }) {
            if (this.accountID || !this.wide) {
              Text(this.settingsTitle()).fontSize(18).fontWeight(FontWeight.Bold).layoutWeight(1)
                .textAlign(this.accountID || this.showAddScene() ? TextAlign.Start : TextAlign.Center)
            } else {
              Blank()
            }
            if (this.showAddScene()) {
              Button('+').type(ButtonType.Circle).width(44).height(44)
                .backgroundColor($r('app.color.surface')).fontColor($r('app.color.accent'))
                .accessibilityText(this.tr('添加场景', 'Add scene'))
                .enabled(!this.busy && !this.commandPending && this.phase === '未连接')
                .onClick(() => { this.showScene(this.selected || this.choices[0].id, true); })
            }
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
          if (this.isResourceGroup() && !this.sceneView) {
            Column() { this.resourceTabs() }.width('100%')
              .padding({ left: this.wide ? 20 : 16, right: this.wide ? 20 : 16, top: 12 })
          }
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
  }
}
