// Holds a continuous task for the life of a VPN session so the host process is
// not suspended in the background: the recovery watcher, the extension binding
// and the disconnect notices all run there. The task's live view is also the
// ongoing connection notice the platform VPN guidelines ask for.
//
// HarmonyOS has no VPN task mode. DATA_TRANSFER is the mode that keeps a
// long-running network session alive; it requires a live view whose progress
// is refreshed at least every 10 minutes, and the system may suspend or cancel
// it when the session moves little data.
import { common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { notificationManager } from '@kit.NotificationKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { appendStatus } from './CoreBridge';
import { readLanguage } from './Prefs';

// Well under the 10-minute progress deadline.
const REFRESH_MS: number = 30000;
const RETRY_MS: number = 30000;
const USER_CANCEL: number = 1;
const USER_REMOVED_NOTIFICATION: number = 3;

export class SessionStatus {
  connected: boolean = false;
  up: number = 0;
  down: number = 0;
}

function errorText(e: Object): string {
  const be = e as BusinessError;
  return be && be.code !== undefined ? 'code=' + be.code + ' ' + be.message : String(e);
}

function bytes(value: number): string {
  const units: string[] = ['B', 'KB', 'MB', 'GB', 'TB'];
  let scaled = value;
  let unit = 0;
  while (scaled >= 1000 && unit < units.length - 1) { scaled /= 1000; unit++; }
  return (unit === 0 ? scaled.toFixed(0) : scaled.toFixed(1)) + ' ' + units[unit];
}

export class SessionKeepAlive {
  private static ctx?: common.UIAbilityContext;
  // Session the task is held for; empty when none is wanted.
  private static token: string = '';
  private static task?: backgroundTaskManager.ContinuousTaskNotification;
  private static acquiring: boolean = false;
  // Bumped whenever the wanted session changes, so a late acquisition is dropped.
  private static generation: number = 0;
  // The user stopped the task from the notification; respect that for this session.
  private static declinedToken: string = '';
  private static nextAttemptAtMs: number = 0;
  private static publishedAtMs: number = 0;
  private static publishedTitle: string = '';
  private static publishFailed: boolean = false;
  private static listening: boolean = false;
  // The system may suspend the task; its live view cannot be updated until it resumes.
  private static suspended: boolean = false;

  private static readonly onCancel = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    const task = SessionKeepAlive.task;
    if (!task || info.id !== task.continuousTaskId) return;
    SessionKeepAlive.task = undefined;
    const detail = info.detailedReason === undefined ? -1 : Number(info.detailedReason);
    const byUser = Number(info.reason) === USER_CANCEL || detail === USER_REMOVED_NOTIFICATION;
    if (byUser) {
      SessionKeepAlive.declinedToken = SessionKeepAlive.token;
    } else {
      SessionKeepAlive.nextAttemptAtMs = Date.now() + RETRY_MS;
    }
    SessionKeepAlive.log('session task cancelled; reason=' + info.reason + ' detail=' + detail +
      (byUser ? ', not renewed for this session' : ', retrying'));
  };

  // With a suspend listener the system suspends the task before cancelling it,
  // and reactivates it when the app returns to the foreground.
  private static readonly onSuspend = (info: backgroundTaskManager.ContinuousTaskSuspendInfo): void => {
    const task = SessionKeepAlive.task;
    if (!task || info.continuousTaskId !== task.continuousTaskId) return;
    if (!info.suspendState) {
      SessionKeepAlive.resumed('resumed');
      return;
    }
    SessionKeepAlive.suspended = true;
    // From API 26 the reason is carried in suspendMessage; suspendReason may read -1.
    const message = info.suspendMessage;
    const reason = message ? Number(message.reason) : Number(info.suspendReason);
    SessionKeepAlive.log('session task suspended; reason=' + reason +
      (message && message.message ? ' (' + message.message + ')' : '') + ', live view paused');
  };

  private static readonly onActive = (info: backgroundTaskManager.ContinuousTaskActiveInfo): void => {
    const task = SessionKeepAlive.task;
    if (task && info.id === task.continuousTaskId) SessionKeepAlive.resumed('active again');
  };

  // The live view lapsed while suspended; publish it on the next poll.
  private static resumed(how: string): void {
    if (!SessionKeepAlive.suspended) return;
    SessionKeepAlive.suspended = false;
    SessionKeepAlive.publishedAtMs = 0;
    SessionKeepAlive.publishedTitle = '';
    SessionKeepAlive.publishFailed = false;
    SessionKeepAlive.log('session task ' + how + ', republishing live view');
  }

  static attach(ctx: common.UIAbilityContext): void {
    SessionKeepAlive.ctx = ctx;
  }

  // Called once a second by the recovery watcher with the live session, or ''
  // when there is none.
  static sync(token: string, status: SessionStatus): void {
    if (token !== SessionKeepAlive.token) {
      SessionKeepAlive.release();
      SessionKeepAlive.token = token;
    }
    if (!token) return;
    if (SessionKeepAlive.task) {
      SessionKeepAlive.refresh(status);
      return;
    }
    if (SessionKeepAlive.acquiring || SessionKeepAlive.declinedToken === token ||
      Date.now() < SessionKeepAlive.nextAttemptAtMs) {
      return;
    }
    SessionKeepAlive.acquire(status);
  }

  static release(): void {
    SessionKeepAlive.generation++;
    SessionKeepAlive.token = '';
    SessionKeepAlive.nextAttemptAtMs = 0;
    SessionKeepAlive.suspended = false;
    const task = SessionKeepAlive.task;
    SessionKeepAlive.task = undefined;
    const ctx = SessionKeepAlive.ctx;
    if (!task || !ctx) return;
    SessionKeepAlive.stopTask(ctx, task);
  }

  // The host ability is going away; its tasks end with it.
  static detach(): void {
    SessionKeepAlive.release();
    if (!SessionKeepAlive.listening) return;
    SessionKeepAlive.listening = false;
    try {
      backgroundTaskManager.off('continuousTaskCancel', SessionKeepAlive.onCancel);
      backgroundTaskManager.off('continuousTaskSuspend', SessionKeepAlive.onSuspend);
      backgroundTaskManager.off('continuousTaskActive', SessionKeepAlive.onActive);
    } catch (e) { /* Already unregistered. */ }
  }

  private static stopTask(ctx: common.UIAbilityContext, task: backgroundTaskManager.ContinuousTaskNotification): void {
    if (task.continuousTaskId === undefined) return;
    // Only this task: location scenes may hold their own.
    backgroundTaskManager.stopBackgroundRunning(ctx, task.continuousTaskId).then(() => {
      SessionKeepAlive.log('session task released');
    }).catch((e: Object) => SessionKeepAlive.log('session task release failed: ' + errorText(e)));
  }

  private static async acquire(status: SessionStatus): Promise<void> {
    const ctx = SessionKeepAlive.ctx;
    if (!ctx) return;
    const generation = SessionKeepAlive.generation;
    SessionKeepAlive.acquiring = true;
    try {
      SessionKeepAlive.listen();
      const agent = await wantAgent.getWantAgent({
        wants: [{ bundleName: ctx.applicationInfo.name, abilityName: 'EntryAbility' }],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 1,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      const request = new backgroundTaskManager.ContinuousTaskRequest();
      request.backgroundTaskModes = [backgroundTaskManager.BackgroundTaskMode.MODE_DATA_TRANSFER];
      request.backgroundTaskSubmodes = [backgroundTaskManager.BackgroundTaskSubmode.SUBMODE_LIVE_VIEW_NOTIFICATION];
      request.wantAgent = agent;
      const task = await backgroundTaskManager.startBackgroundRunning(ctx, request);
      if (generation !== SessionKeepAlive.generation) {
        // The session ended while the request was in flight.
        SessionKeepAlive.stopTask(ctx, task);
        return;
      }
      SessionKeepAlive.task = task;
      SessionKeepAlive.suspended = false;
      SessionKeepAlive.publishedAtMs = 0;
      SessionKeepAlive.publishFailed = false;
      SessionKeepAlive.log('session task held; id=' + task.continuousTaskId + ' notification=' + task.notificationId);
      SessionKeepAlive.refresh(status);
    } catch (e) {
      SessionKeepAlive.nextAttemptAtMs = Date.now() + RETRY_MS;
      SessionKeepAlive.log('session task request failed, retrying in ' + RETRY_MS / 1000 + ' s: ' + errorText(e));
    } finally {
      SessionKeepAlive.acquiring = false;
    }
  }

  private static listen(): void {
    if (SessionKeepAlive.listening) return;
    try {
      backgroundTaskManager.on('continuousTaskCancel', SessionKeepAlive.onCancel);
      SessionKeepAlive.listening = true;
    } catch (e) {
      SessionKeepAlive.log('cancel listener unavailable: ' + errorText(e));
      return;
    }
    try {
      backgroundTaskManager.on('continuousTaskSuspend', SessionKeepAlive.onSuspend);
      backgroundTaskManager.on('continuousTaskActive', SessionKeepAlive.onActive);
    } catch (e) {
      SessionKeepAlive.log('suspend listener unavailable: ' + errorText(e));
    }
  }

  // Republishes on a state change, and on a timer to keep the progress current.
  private static refresh(status: SessionStatus): void {
    const task = SessionKeepAlive.task;
    const ctx = SessionKeepAlive.ctx;
    if (!task || !ctx || SessionKeepAlive.suspended) return;
    const zh = readLanguage(ctx.filesDir) !== 'en';
    const title = status.connected ? (zh ? 'XDial 已连接' : 'XDial connected') :
      (zh ? 'XDial 正在连接' : 'XDial connecting');
    const now = Date.now();
    if (title === SessionKeepAlive.publishedTitle && now - SessionKeepAlive.publishedAtMs < REFRESH_MS) return;
    SessionKeepAlive.publishedTitle = title;
    SessionKeepAlive.publishedAtMs = now;
    const text = '↑ ' + bytes(status.up) + '  ↓ ' + bytes(status.down);
    const data: Record<string, Object> = {};
    data['title'] = title;
    data['fileName'] = text;
    const request: notificationManager.NotificationRequest = {
      id: task.notificationId,
      notificationSlotType: notificationManager.SlotType.LIVE_VIEW,
      isAlertOnce: true,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW,
        systemLiveView: { typeCode: 8, title: title, text: text }
      },
      // A tunnel has no completion percentage; the template carries the totals.
      template: { name: 'downloadTemplate', data: data }
    };
    notificationManager.publish(request).then(() => {
      if (SessionKeepAlive.publishFailed) SessionKeepAlive.log('live view published again');
      SessionKeepAlive.publishFailed = false;
    }).catch((e: Object) => {
      // Log once per run of failures; the task is cancelled if updates stay missing.
      if (!SessionKeepAlive.publishFailed) SessionKeepAlive.log('live view publish failed: ' + errorText(e));
      SessionKeepAlive.publishFailed = true;
    });
  }

  private static log(message: string): void {
    const ctx = SessionKeepAlive.ctx;
    if (ctx) appendStatus(ctx.filesDir, '[host] ' + message);
  }
}
