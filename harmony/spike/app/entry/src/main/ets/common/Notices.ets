// Connection notices, matching the iOS set: an unexpected drop, the matching
// reconnect, and a completed scenario switch. Both are off until the user enables
// them. Called from the UI process (extension loss) and the VPN extension (underlay loss).
import { notificationManager } from '@kit.NotificationKit';
import { fileIo } from '@kit.CoreFileKit';
import { appendStatus } from './CoreBridge';
import { atomicWrite } from './ProfileStore';
import { NOTIFY_DISCONNECT, NOTIFY_SCENARIO, readFlag, readLanguage } from './Prefs';

const CONNECTION_ID: number = 1;
const SCENARIO_ID: number = 2;
// Present only between a "disconnected, reconnecting" notice and its follow-up.
const PENDING: string = 'notice-pending-reconnect';

function tr(dir: string, zh: string, en: string): string {
  return readLanguage(dir) === 'en' ? en : zh;
}

async function post(dir: string, id: number, title: string, text: string): Promise<void> {
  try {
    await notificationManager.publish({
      id: id,
      notificationSlotType: notificationManager.SlotType.SERVICE_INFORMATION,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: title, text: text }
      }
    });
  } catch (e) {
    appendStatus(dir, '[notice] publish failed: ' + JSON.stringify(e));
  }
}

export function clearPendingReconnect(dir: string): void {
  try {
    if (fileIo.accessSync(dir + '/' + PENDING)) fileIo.unlinkSync(dir + '/' + PENDING);
  } catch (e) {
    // Nothing pending.
  }
}

// One notice per outage: repeated recovery attempts do not post again.
export async function noticeDisconnect(dir: string, reconnecting: boolean): Promise<void> {
  if (!readFlag(dir, NOTIFY_DISCONNECT, false)) return;
  if (reconnecting) {
    if (fileIo.accessSync(dir + '/' + PENDING)) return;
    atomicWrite(dir + '/' + PENDING, '1');
  } else {
    clearPendingReconnect(dir);
  }
  await post(dir, CONNECTION_ID, tr(dir, 'XDial 意外断线', 'XDial disconnected unexpectedly'),
    reconnecting ? tr(dir, '正在重连…', 'Reconnecting…') : tr(dir, '连接已中断。', 'The connection was lost.'));
}

export async function noticeReconnected(dir: string, scenario: string): Promise<void> {
  if (!fileIo.accessSync(dir + '/' + PENDING)) return;
  clearPendingReconnect(dir);
  if (!readFlag(dir, NOTIFY_DISCONNECT, false)) return;
  await post(dir, CONNECTION_ID, tr(dir, 'XDial 已重连', 'XDial reconnected'), scenario || 'XDial');
}

export async function noticeScenario(dir: string, scenario: string): Promise<void> {
  if (!readFlag(dir, NOTIFY_SCENARIO, false)) return;
  await post(dir, SCENARIO_ID, tr(dir, 'XDial 场景已切换', 'XDial switched scenarios'), scenario || 'XDial');
}
