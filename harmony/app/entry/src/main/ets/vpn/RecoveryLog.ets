import { hilog } from '@kit.PerformanceAnalysisKit';

// The acceptance build replaces this module to collect numeric traffic totals.
// Production never reads the bridge or formats arbitrary strings for logging.
export function record(_dir: string, event: string, _handle: number = 0, phase: string = '',
  epoch: number = 0, _network: string = ''): void {
  if (event === 'failed' || event === 'stop') {
    hilog.info(0, 'XDialVPN', '%{public}s', event);
    return;
  }
  const phases = ['connecting', 'connected', 'waiting_network', 'backoff', 'closing', 'failed'];
  if (!phases.includes(phase) || !Number.isSafeInteger(epoch) || epoch < 0) return;
  hilog.info(0, 'XDialVPN', 'state %{public}s #%{public}d', phase, epoch);
}
