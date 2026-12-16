import { util } from '@kit.ArkTS';
import { saveSelection } from '../Profile';
import { Request, Scenarios } from '../Session';
import bridge from 'libxdialbridge.so';

// A consumed ticket cannot select a second time, even after switching back.
export class ScenarioSession {
  view: Scenarios = new Scenarios();
  ticket: string = util.generateRandomUUID();
  message: string = '';
  version: Uint8Array = new Uint8Array(0);
  private timer: number = -1;
  private serial: number = 0;
  private saving: string = '';

  select(cmd: Request, handle: number, dir: string, current: () => boolean, changed: () => void): void {
    const index = cmd.selection;
    if (cmd.ticket !== this.ticket || index === undefined || !Number.isSafeInteger(index) ||
        index < 1 || index > this.view.labels.length || index === this.view.selected || !current()) return;
    this.ticket = util.generateRandomUUID();
    try {
      bridge.selectScenario(handle, index);
    } catch {
      this.message = '切换失败，已保留原场景';
      return;
    }
    this.message = '';
    this.view.selected = index;
    clearTimeout(this.timer);
    const serial = ++this.serial;
    this.saving = '正在保存场景';
    const valid = (): boolean => serial === this.serial && current();
    const persist = async (): Promise<void> => {
      try {
        await saveSelection(dir, this.version, index, valid);
        if (!valid()) return;
        this.saving = '';
      } catch {
        if (!valid()) return;
        this.saving = '场景已切换，保存失败，将自动重试';
        this.timer = setTimeout(() => { if (valid()) persist(); }, 5000);
      }
      changed();
    };
    persist();
  }

  status(): string {
    return [this.message, this.saving].filter((value: string) => value.length > 0).join(' · ');
  }

  close(): void {
    ++this.serial;
    clearTimeout(this.timer);
  }
}
