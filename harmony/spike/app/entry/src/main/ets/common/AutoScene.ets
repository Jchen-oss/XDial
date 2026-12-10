import { connection, http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import wifiManager from '@ohos.wifiManager';

// What the app can see of the current network: the Wi-Fi name and, when the
// decision needs it, the country the local network exits from. The decision
// itself is the shared Go policy (profile op `auto_pick`).
export class SsidReading {
  ssid: string = '';
  // The system refused the Wi-Fi permission, so "no name" does not mean "not on Wi-Fi".
  denied: boolean = false;
}

export class CountryReading {
  code: string = '';
  // Which service answered, or which ones failed; shown in diagnostics only.
  note: string = '';
}

export class AutoPick {
  scenario_id: string = '';
  reason: string = '';
  needs_country: boolean = false;
}

const UNKNOWN_SSIDS: string[] = ['', '<unknown ssid>', '0x'];

export function readSsid(): SsidReading {
  const reading = new SsidReading();
  try {
    if (!wifiManager.isWifiActive() || !wifiManager.isConnected()) return reading;
    let name = wifiManager.getLinkedInfoSync().ssid.trim();
    if (name.length >= 2 && name.startsWith('"') && name.endsWith('"')) name = name.substring(1, name.length - 1);
    reading.ssid = UNKNOWN_SSIDS.includes(name.toLowerCase()) ? '' : name;
  } catch (e) {
    reading.denied = (e as BusinessError).code === 201;
  }
  return reading;
}

// Apple's region service replies with a bare two-letter code in the body.
export function parseAppleReply(body: string): string {
  for (const line of body.split(/\r?\n/)) {
    const text = line.trim();
    if (/^[A-Z]{2}$/.test(text)) return text;
  }
  return '';
}

// Cloudflare's trace has a `loc=XX` line; XX and T1 mean "unknown".
export function parseCloudflareTrace(body: string): string {
  for (const line of body.split(/\r?\n/)) {
    if (!line.startsWith('loc=')) continue;
    const code = line.substring(4).trim().toUpperCase();
    if (/^[A-Z]{2}$/.test(code) && code !== 'XX' && code !== 'T1') return code;
  }
  return '';
}

async function fetchText(url: string, timeoutMs: number): Promise<string> {
  const request = http.createHttp();
  try {
    const response = await request.request(url, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: timeoutMs,
      readTimeout: timeoutMs,
      header: { 'User-Agent': 'XDial' }
    });
    return response.responseCode === 200 ? String(response.result) : '';
  } catch (e) {
    return '';
  } finally {
    request.destroy();
  }
}

const COUNTRY_TIMEOUT_MS = 8000;
const COUNTRY_STAGGER_MS = 1500;

// Apple first, Cloudflare after a short stagger (or at once if Apple fails
// early); the first valid answer wins. Call only while no VPN is up: with a
// tunnel the request would leave through it and report the wrong country.
export function lookupCountry(): Promise<CountryReading> {
  return new Promise<CountryReading>((resolve) => {
    const failed: string[] = [];
    let settled = false;
    let cloudflareStarted = false;
    let pending = 1;
    const finish = (code: string, note: string): void => {
      if (settled) return;
      settled = true;
      const reading = new CountryReading();
      reading.code = code;
      reading.note = note;
      resolve(reading);
    };
    const settleFailure = (): void => {
      if (--pending === 0 && !settled) finish('', failed.join(','));
    };
    const startCloudflare = (): void => {
      if (cloudflareStarted || settled) return;
      cloudflareStarted = true;
      pending++;
      fetchText('https://www.cloudflare.com/cdn-cgi/trace', COUNTRY_TIMEOUT_MS).then((body: string) => {
        const code = parseCloudflareTrace(body);
        if (code) finish(code, 'cloudflare-trace');
        else { failed.push(body ? 'cloudflare-trace:invalid' : 'cloudflare-trace:no-reply'); settleFailure(); }
      });
    };
    fetchText('https://gspe1-ssl.ls.apple.com/pep/gcc', COUNTRY_TIMEOUT_MS).then((body: string) => {
      const code = parseAppleReply(body);
      if (code) { finish(code, 'apple-gcc'); return; }
      failed.push(body ? 'apple-gcc:invalid' : 'apple-gcc:no-reply');
      startCloudflare();
      settleFailure();
    });
    setTimeout(startCloudflare, COUNTRY_STAGGER_MS);
    setTimeout(() => { finish('', failed.join(',') || 'timeout'); }, COUNTRY_TIMEOUT_MS + 500);
  });
}

// Don't bounce back to a scenario we just left automatically while connected:
// two conflicting observations (for example a probe that slipped through the
// tunnel) must stop and suggest, not drop and reconnect over and over. Mirrors
// the cooldown in core/mobile ScenarioController (10 minutes).
const DEPARTURE_WINDOW_MS = 600000;

class Departure {
  from: string = '';
  at: number = 0;
}

export class SwitchGuard {
  private departures: Departure[] = [];

  note(from: string, now: number): void {
    const entry = new Departure();
    entry.from = from;
    entry.at = now;
    this.departures = this.departures.filter((item: Departure) => now - item.at <= DEPARTURE_WINDOW_MS);
    this.departures.push(entry);
  }

  allows(target: string, connected: boolean, now: number): boolean {
    if (!connected) return true;
    return !this.departures.some((item: Departure) => item.from === target && now - item.at <= DEPARTURE_WINDOW_MS);
  }
}

// Reports physical network changes (Wi-Fi joined, left or swapped, cellular
// gained or lost). A burst of system events collapses into one callback.
export class NetworkWatcher {
  private net: connection.NetConnection | undefined;
  private wifiHandler: ((state: number) => void) | undefined;
  private timer: number = -1;

  start(onChange: () => void): void {
    this.stop();
    const fire = (): void => {
      clearTimeout(this.timer);
      this.timer = setTimeout(onChange, 1500);
    };
    try {
      this.net = connection.createNetConnection();
      this.net.on('netAvailable', fire);
      this.net.on('netLost', fire);
      this.net.register(() => {});
    } catch (e) {
      this.net = undefined;
    }
    try {
      this.wifiHandler = (): void => fire();
      wifiManager.on('wifiConnectionChange', this.wifiHandler);
    } catch (e) {
      this.wifiHandler = undefined;
    }
  }

  stop(): void {
    clearTimeout(this.timer);
    try { this.net?.unregister(() => {}); } catch (e) { /* already gone */ }
    this.net = undefined;
    try { if (this.wifiHandler) wifiManager.off('wifiConnectionChange', this.wifiHandler); } catch (e) { /* already gone */ }
    this.wifiHandler = undefined;
  }
}
