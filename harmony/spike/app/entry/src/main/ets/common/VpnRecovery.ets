import { common, Want } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { vpnExtension } from '@kit.NetworkKit';
import { process, util } from '@kit.ArkTS';
import { atomicWrite } from './ProfileStore';
import { appendStatus, call, collectNetwork } from './CoreBridge';
import { clearPendingReconnect, noticeDisconnect } from './Notices';
import { AUTO_RECONNECT, readFlag } from './Prefs';
import { clearProbeFiles, ConnectionEventKind, recordConnection, TimelineWriter } from './ConnectionDiagnostics';
import { ExtensionBinding } from './ExtensionBinding';
import { SessionKeepAlive, SessionStatus } from './SessionKeepAlive';

function intentPath(dir: string): string { return dir + '/vpn-request'; }
function ownerPath(dir: string, token: string): string { return dir + '/vpn-owner-' + token; }

export function requested(dir: string): string {
  try { return fileIo.readTextSync(intentPath(dir)); } catch (e) { return ''; }
}

function write(path: string, value: string): void {
  const file = fileIo.openSync(path, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try { fileIo.writeSync(file.fd, value); } finally { fileIo.closeSync(file); }
}

// Shared by the page and recovery watcher in the host process.
let stoppingToken = '';
const START_TIMEOUT_MS = 45000;
export async function stopRequest(dir: string, bundle: string, token: string): Promise<void> {
  stoppingToken = token;
  // Unbind first so the connection does not hold the extension after the stop.
  ExtensionBinding.release();
  SessionKeepAlive.release();
  recordConnection(dir, TimelineWriter.App, ConnectionEventKind.Disconnect);
  try {
    // A request awaiting system authorization may never get a response.
    if (fileIo.accessSync(ownerPath(dir, token))) {
      await vpnExtension.stopVpnExtensionAbility(vpnWant(bundle, token));
    }
    endRequest(dir, token);
    recordConnection(dir, TimelineWriter.App, ConnectionEventKind.Disconnected);
    // A manual disconnect cancels a pending "reconnected" notice, as on iOS.
    clearPendingReconnect(dir);
  } finally { stoppingToken = ''; }
}

export function publishScenario(dir: string, token: string, scenario: string): void {
  if (requested(dir) !== token) return;
  try { atomicWrite(dir + '/vpn-scene-' + token, scenario); } catch (e) {
    appendStatus(dir, '[vpn] unable to publish active scenario');
  }
}

export function beginRequest(dir: string, onOpen: boolean = false): string {
  const token = util.generateRandomUUID();
  clearPendingReconnect(dir);
  write(intentPath(dir), token);
  recordConnection(dir, TimelineWriter.App, onOpen ? ConnectionEventKind.ConnectOnOpen : ConnectionEventKind.Connect);
  return token;
}

export function endRequest(dir: string, token: string): void {
  if (!token) return;
  if (requested(dir) === token) fileIo.unlinkSync(intentPath(dir));
  const scene = dir + '/vpn-scene-' + token;
  if (fileIo.accessSync(scene)) fileIo.unlinkSync(scene);
  const candidate = dir + '/candidate-' + token;
  if (fileIo.accessSync(candidate)) fileIo.unlinkSync(candidate);
  const owner = ownerPath(dir, token);
  if (fileIo.accessSync(owner)) fileIo.unlinkSync(owner);
  const traffic = trafficPath(dir, token);
  if (fileIo.accessSync(traffic)) fileIo.unlinkSync(traffic);
  clearProbeFiles(dir, token);
}

// Cumulative byte counters the extension publishes once a second for the UI.
export function trafficPath(dir: string, token: string): string { return dir + '/vpn-traffic-' + token; }
export class TrafficSample { up: number = 0; down: number = 0; at: number = 0; }

// The extension rewrites the sample every second, so `at` doubles as its heartbeat.
export function readTraffic(dir: string, token: string): TrafficSample | undefined {
  try { return JSON.parse(fileIo.readTextSync(trafficPath(dir, token))) as TrafficSample; } catch (e) { return undefined; }
}

export function acknowledge(dir: string, token: string): void {
  if (requested(dir) === token) write(ownerPath(dir, token), process.pid.toString());
}

// The extension writes this marker only after the tunnel starts. The timestamp
// survives reopening the UI and never includes time spent waiting for VPN setup.
export function sessionConnectedAt(dir: string, token: string): number {
  try { return fileIo.statSync(ownerPath(dir, token)).mtime * 1000; } catch (e) { return 0; }
}

// Only a running core acknowledges ownership after the system TUN starts.
export async function sessionState(dir: string, token: string): Promise<string> {
  if (!token) return '未连接';
  let pid = 0;
  try {
    pid = Number(fileIo.readTextSync(ownerPath(dir, token)));
  } catch (e) {
    if (requested(dir) === token && Date.now() - fileIo.statSync(intentPath(dir)).mtime * 1000 > START_TIMEOUT_MS) {
      endRequest(dir, token);
      recordConnection(dir, TimelineWriter.App, ConnectionEventKind.ConnectTimeout);
      appendStatus(dir, '[host] VPN startup timed out before acknowledgement');
      return '未连接';
    }
    return '正在连接';
  }
  return await call('session_alive', '', '', '', pid) === 'yes' ? '已连接' : '正在恢复';
}

export function vpnWant(bundle: string, token: string): Want {
  return { bundleName: bundle, abilityName: 'XDialVpnAbility', parameters: { profile: 'direct', request: token } };
}

// Lives in the application process so reclaiming the VPN extension also
// releases its PID while the outstanding user request remains observable.
// It also keeps the host bound to the live extension and holds the session's
// continuous task, independent of the reconnect switches, so the watcher keeps
// running while the app is in the background.
export function watchRecovery(ctx: common.UIAbilityContext): () => void {
  const dir = ctx.filesDir;
  const bundle = ctx.applicationInfo.name;
  ExtensionBinding.attach(ctx);
  SessionKeepAlive.attach(ctx);
  let closed = false;
  let timer = -1;
  const poll = async (): Promise<void> => {
    let delay = 1000;
    try {
      const token = requested(dir);
      const live = token && stoppingToken !== token ? token : '';
      const status = new SessionStatus();
      status.connected = live !== '' && fileIo.accessSync(ownerPath(dir, live));
      const traffic = status.connected ? readTraffic(dir, live) : undefined;
      if (traffic) {
        status.up = traffic.up;
        status.down = traffic.down;
      }
      // Every connection entry goes through the request file, so this covers all of them.
      SessionKeepAlive.sync(live, status);
      if (status.connected) {
        ExtensionBinding.sync(live, traffic?.at ?? 0);
      } else {
        ExtensionBinding.release();
      }
      if (token && stoppingToken !== token && fileIo.accessSync(ownerPath(dir, token)) &&
        !readFlag(dir, AUTO_RECONNECT, true)) {
        // Auto reconnect is off: once the extension is gone, end the request so the
        // UI shows the real state instead of waiting for a restart that never comes.
        const pid = Number(fileIo.readTextSync(ownerPath(dir, token)));
        if (await call('session_alive', '', '', '', pid) !== 'yes' && stoppingToken !== token && requested(dir) === token) {
          recordConnection(dir, TimelineWriter.App, ConnectionEventKind.ProcessExited);
          appendStatus(dir, '[host] VPN exited, auto reconnect off; pid=' + pid.toString());
          endRequest(dir, token);
          await noticeDisconnect(dir, false);
        }
      } else if (token && stoppingToken !== token && fileIo.accessSync(ownerPath(dir, token))) {
        const facts = collectNetwork();
        const network = facts.ifname && facts.dns.length ? JSON.stringify([facts.ifname, facts.dns]) : '';
        const deadPid = await call('recovery_attempt', ownerPath(dir, token), network);
        if (/^[0-9]+$/.test(deadPid) && !closed && stoppingToken !== token && requested(dir) === token) {
          recordConnection(dir, TimelineWriter.App, ConnectionEventKind.Reconnect);
          appendStatus(dir, '[host] restarting VPN after exit of pid=' + deadPid);
          await noticeDisconnect(dir, true);
          await vpnExtension.startVpnExtensionAbility(vpnWant(bundle, token));
          delay = 5000;
        }
      }
    } catch (e) {
      appendStatus(dir, '[host] recovery error: ' + (e as Error).message);
    } finally {
      if (!closed) timer = setTimeout(poll, delay);
    }
  };
  timer = setTimeout(poll, 1000);
  return (): void => { closed = true; clearTimeout(timer); ExtensionBinding.release(); SessionKeepAlive.detach(); };
}
