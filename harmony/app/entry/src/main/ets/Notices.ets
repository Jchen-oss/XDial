import { localize, readLanguage } from './Language';
import { notificationManager } from '@kit.NotificationKit';
import { Preference, readFlag } from './DisplaySettings';

// Do not put profile names, network identifiers or raw errors on the lock screen.
export async function notify(dir: string, key: Preference, message: string): Promise<void> {
  try {
    if (!readFlag(dir, key)) return;
    await notificationManager.publish({
      id: key === Preference.SceneNotice ? 2 : 1,
      notificationSlotType: notificationManager.SlotType.SERVICE_INFORMATION,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: 'XDial', text: localize(message, readLanguage(dir)) }
      }
    });
  } catch {
    // Notification permission may have been revoked. Never interrupt a VPN transaction.
  }
}
