import { fileIo } from '@kit.CoreFileKit';
import { atomicWrite } from './ProfileStore';

export enum ConnectionEventKind {
  Connect = 'connect',
  ConnectOnOpen = 'connect-on-open',
  Prepare = 'prepare',
  TunnelCreated = 'tunnel-created',
  Connected = 'connected',
  ConnectFailed = 'connect-failed',
  ConnectTimeout = 'connect-timeout',
  Disconnect = 'disconnect',
  Disconnected = 'disconnected',
  ProcessExited = 'process-exited',
  Reconnect = 'reconnect',
  UnderlayLost = 'underlay-lost',
  UnderlayRestored = 'underlay-restored',
  NetworkChanged = 'network-changed',
  SceneChanged = 'scene-changed',
  SceneSwitchFailed = 'scene-switch-failed',
  Probe = 'probe'
}

export enum TimelineWriter {
  App = 'app',
  Tunnel = 'tunnel'
}

export class ConnectionEvent {
  at: number = 0;
  kind: ConnectionEventKind = ConnectionEventKind.Connect;
}

export const TIMELINE_PREFIX: string = 'connection-timeline-';
export const PROBE_PREFIX: string = 'vpn-egress-';
const eventsPerWriter = 32;

function timelinePath(dir: string, writer: TimelineWriter): string {
  return dir + '/' + TIMELINE_PREFIX + writer + '.json';
}

function readTimeline(dir: string, writer: TimelineWriter): ConnectionEvent[] {
  try {
    const events = JSON.parse(fileIo.readTextSync(timelinePath(dir, writer))) as ConnectionEvent[];
    return events.slice(-eventsPerWriter).filter((event: ConnectionEvent) =>
      Number.isFinite(event.at) && event.at > 0);
  } catch (e) {
    return [];
  }
}

export function recordConnection(dir: string, writer: TimelineWriter, kind: ConnectionEventKind): void {
  try {
    const now = Date.now();
    const history = readTimeline(dir, writer);
    // Each process owns its file. A reader sees either the old or new snapshot.
    const event: ConnectionEvent = { at: now, kind: kind };
    history.push(event);
    atomicWrite(timelinePath(dir, writer), JSON.stringify(history.slice(-eventsPerWriter)));
  } catch (e) {
    // Diagnostics never interfere with a connection or recovery.
  }
}

export function recentConnectionEvents(dir: string): ConnectionEvent[] {
  return readTimeline(dir, TimelineWriter.App).concat(readTimeline(dir, TimelineWriter.Tunnel))
    .sort((a: ConnectionEvent, b: ConnectionEvent) => a.at - b.at).slice(-24);
}

export class EgressReading {
  kind: string = '';
  address?: string;
  elapsed_ms: number = 0;
}

export class EgressProbeResult {
  id: string = '';
  scenario: string = '';
  at: number = 0;
  readings: EgressReading[] = [];
  omitted: number = 0;
  unavailable?: boolean;
}

export function probeRequestPath(dir: string, token: string): string {
  return dir + '/' + PROBE_PREFIX + 'request-' + token;
}

export function probeResultPath(dir: string, token: string): string {
  return dir + '/' + PROBE_PREFIX + 'result-' + token;
}

export function readProbeRequest(dir: string, token: string): string {
  try { return fileIo.readTextSync(probeRequestPath(dir, token)); } catch (e) { return ''; }
}

export function readProbeResult(dir: string, token: string): EgressProbeResult | undefined {
  if (!token) return undefined;
  try {
    return JSON.parse(fileIo.readTextSync(probeResultPath(dir, token))) as EgressProbeResult;
  } catch (e) {
    return undefined;
  }
}

export function clearProbeFiles(dir: string, token: string): void {
  for (const path of [probeRequestPath(dir, token), probeResultPath(dir, token)]) {
    try { fileIo.unlinkSync(path); } catch (e) { /* File is usually absent. */ }
  }
}
