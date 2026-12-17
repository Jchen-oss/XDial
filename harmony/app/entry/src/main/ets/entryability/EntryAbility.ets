import { initializeSeed } from '../Seed';
import { UIAbility } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

export default class EntryAbility extends UIAbility {
  onWindowStageCreate(stage: window.WindowStage): void {
    initializeSeed(this.context).catch(() => {
      console.error('XDial could not initialize the bundled profile');
    }).finally(() => this.show(stage));
  }

  private show(stage: window.WindowStage): void {
    stage.loadContent('pages/Index', err => {
      if (err.code) console.error('XDial page load failed: ' + err.code);
    });
  }
}
