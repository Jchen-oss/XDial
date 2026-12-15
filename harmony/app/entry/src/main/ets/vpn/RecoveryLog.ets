import { hilog } from '@kit.PerformanceAnalysisKit';

export function record(_dir: string, message: string): void {
  hilog.info(0, 'XDialVPN', '%{public}s', message);
}
