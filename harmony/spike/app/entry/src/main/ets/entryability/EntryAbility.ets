import { UIAbility } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

import { watchRecovery } from '../common/VpnRecovery';

export default class EntryAbility extends UIAbility {
  private stopWatching?: () => void;

  onCreate(): void {
    this.stopWatching = watchRecovery(this.context.filesDir, this.context.applicationInfo.name);
  }

  onDestroy(): void { this.stopWatching?.(); }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    AppStorage.setOrCreate<string>('filesDir', this.context.filesDir);
    windowStage.loadContent('pages/Index');
  }
}
