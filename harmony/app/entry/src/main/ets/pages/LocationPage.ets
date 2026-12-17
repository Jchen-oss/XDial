import { common } from '@kit.AbilityKit';
import { Choice } from '../Catalog';
import { Preference, saveFlag } from '../DisplaySettings';
import { ScenePlace, canUseLocation, locate, requestLocation, writePlaces } from '../LocationScenes';

@Component
export struct LocationPage {
  @Consume lang: string;
  @Prop choices: Choice[];
  @Link places: ScenePlace[];
  @Link locationEnabled: boolean;
  changed: () => void = () => {};
  private ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
  private placeSaveRevision: number = 0;
  @State savingPlace: string = '';
  @State locationNotice: string = '';
  @State preciseLocation: boolean = false;
  @State backgroundLocation: boolean = false;

  aboutToAppear(): void { this.refreshLocationPermissions(); }
  aboutToDisappear(): void { this.cancelSavePlace(); }
  private tr(zh: string, en: string): string { return this.lang === 'en' ? en : zh; }

  private refreshLocationPermissions(): void {
    this.preciseLocation = canUseLocation(this.ctx);
    this.backgroundLocation = this.preciseLocation && canUseLocation(this.ctx, true);
  }

  private changeLocationEnabled(on: boolean): void {
    try {
      saveFlag(this.ctx.filesDir, Preference.Location, on);
      this.locationEnabled = on;
      if (!on) this.cancelSavePlace();
      this.locationNotice = '';
      this.changed();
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
      this.changed();
    }
  }

  private async savePlace(id: string): Promise<void> {
    if (!this.locationEnabled || this.savingPlace) return;
    const revision = ++this.placeSaveRevision;
    this.savingPlace = id;
    this.locationNotice = '';
    try {
      const fix = await locate();
      if (revision !== this.placeSaveRevision || !this.choices.some((item: Choice) => item.id === id)) return;
      const place = new ScenePlace();
      place.scenarioID = id;
      place.latitude = fix.latitude;
      place.longitude = fix.longitude;
      const places = this.places.filter((item: ScenePlace) => item.scenarioID !== id).concat([place]);
      writePlaces(this.ctx.filesDir, places);
      this.places = places;
      this.changed();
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
      this.changed();
    } catch (e) {
      this.locationNotice = this.tr('无法移除地点，请重试。', 'Could not remove the place. Try again.');
    }
  }
  @Builder
  locationSettings() {
    Column({ space: 12 }) {
      Column() {
        Row() {
          Text(this.tr('按地点切换场景', 'Switch scenarios by location')).layoutWeight(1).fontColor($r('app.color.ink'))
          Toggle({ type: ToggleType.Switch, isOn: this.locationEnabled }).selectedColor($r('app.color.accent'))
            .accessibilityText(this.tr('按地点切换场景', 'Switch scenarios by location'))
            .onChange((on: boolean) => this.changeLocationEnabled(on))
        }.width('100%').padding(12)
      }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(16)
      Text(this.tr('连接 VPN 并开启自动场景后，地点优先于 Wi-Fi 和出口地区。位置仅在本机使用。授权后台定位后，切到后台也可匹配，可能增加耗电。',
        'While VPN and automatic scenarios are on, saved places take priority over Wi-Fi and exit region. Location stays on this device. Allowing background location lets matching continue when the app is in the background and may use more battery.')).fontSize(13).fontColor($r('app.color.ink_secondary'))
      if (this.locationEnabled) {
        if (!this.preciseLocation) {
          Button(this.tr('允许精确定位', 'Allow precise location')).onClick(() => { this.allowLocation(false); })
        } else {
          if (!this.backgroundLocation) {
            Button(this.tr('允许后台定位', 'Allow background location')).onClick(() => { this.allowLocation(true); })
          }
          if (this.choices.length) {
            Column() {
              ForEach(this.choices, (item: Choice, index: number) => {
                if (index) { Divider() }
                Row({ space: 12 }) {
                  Text(item.name || item.id).layoutWeight(1).fontColor($r('app.color.ink'))
                  if (this.places.some((place: ScenePlace) => place.scenarioID === item.id)) {
                    Button(this.tr('移除地点', 'Remove place')).fontColor($r('app.color.danger'))
                      .backgroundColor($r('app.color.surface_muted')).onClick(() => { this.removePlace(item.id); })
                  } else {
                    Button(this.tr('使用当前位置', 'Use current location')).enabled(!this.savingPlace)
                      .onClick(() => { this.savePlace(item.id); })
                  }
                }.width('100%').padding(12)
              }, (item: Choice) => item.id)
            }.width('100%').backgroundColor($r('app.color.surface')).borderRadius(16)
            Text(this.tr('每个场景可登记一个地点，半径 300 米。', 'Save one place per scenario, with a radius of 300 metres.')).fontSize(13).fontColor($r('app.color.ink_secondary'))
          }
          if (this.savingPlace) {
            Row({ space: 8 }) {
              LoadingProgress().width(24).height(24)
              Text(this.tr('正在获取精确位置…', 'Waiting for an accurate location…')).layoutWeight(1)
              Button(this.tr('取消', 'Cancel')).onClick(() => { this.cancelSavePlace(); })
            }.width('100%')
          }
        }
        if (this.locationNotice) { Text(this.locationNotice).fontSize(13).fontColor($r('app.color.ink_secondary')) }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  build() { this.locationSettings() }
}
