// Preferences shared by the UI and the VPN extension. They run in different
// processes, so each value is a small file in filesDir rather than in-memory state.
import { fileIo } from '@kit.CoreFileKit';
import { i18n } from '@kit.LocalizationKit';
import { atomicWrite } from './ProfileStore';

// Kept from the first release, which stored the flag as a marker file.
export const CONNECT_ON_OPEN: string = 'connect-on-open';
// Restart the VPN after its process is lost. Default on, matching iOS.
export const AUTO_RECONNECT: string = 'pref-auto-reconnect';
// Bring the tunnel back when the underlay network returns. Default on, matching iOS.
export const NETWORK_RECONNECT: string = 'pref-network-reconnect';
export const NOTIFY_DISCONNECT: string = 'pref-notify-disconnect';
export const NOTIFY_SCENARIO: string = 'pref-notify-scenario';
export const AUTO_SCENE: string = 'pref-auto-scene';
const LANGUAGE: string = 'pref-language';

export function readFlag(dir: string, name: string, fallback: boolean): boolean {
  try {
    return fileIo.readTextSync(dir + '/' + name).trim() === '1';
  } catch (e) {
    return fallback;
  }
}

export function writeFlag(dir: string, name: string, on: boolean): void {
  atomicWrite(dir + '/' + name, on ? '1' : '0');
}

// 'zh' or 'en'. Until the user picks one, follow the system language as iOS does.
export function readLanguage(dir: string): string {
  try {
    const stored = fileIo.readTextSync(dir + '/' + LANGUAGE).trim();
    if (stored === 'zh' || stored === 'en') return stored;
  } catch (e) {
    // Not chosen yet.
  }
  return systemLanguage();
}

export function writeLanguage(dir: string, lang: string): void {
  atomicWrite(dir + '/' + LANGUAGE, lang === 'en' ? 'en' : 'zh');
}

function systemLanguage(): string {
  try {
    return i18n.System.getSystemLanguage().startsWith('zh') ? 'zh' : 'en';
  } catch (e) {
    return 'zh';
  }
}
