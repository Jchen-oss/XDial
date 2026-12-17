import wifiManager from '@ohos.wifiManager';
import bridge from 'libxdialbridge.so';
import { loadSessionProfile } from './Profile';

import { lookupCountry } from './Country';

interface Match {
  scenario_id: string;
  needs_country: boolean;
}

class Facts {
  ssid: string = '';
  country: string = '';
}

export class Decision {
  id: string = '';
  note: string = '当前网络没有对应场景，沿用所选场景';
}

// Network facts stay in memory. The shared selector owns case-sensitive matching.
export async function survey(dir: string, wifi: boolean, place: string, offline: boolean): Promise<Decision> {
  const result = new Decision();
  if (place) {
    result.id = place;
    result.note = '已按保存的地点选择场景';
    return result;
  }
  const facts = new Facts();
  if (wifi) {
    try {
      facts.ssid = currentWifi();
      if (!facts.ssid) result.note = '未获取到 Wi-Fi 名称，沿用所选场景';
    } catch {
      result.note = '无法读取 Wi-Fi 名称，沿用所选场景';
    }
  }
  const saved = await loadSessionProfile(dir);
  const pick = (): Match | null =>
    JSON.parse(bridge.document(saved.profile, 'pickNetwork', JSON.stringify(facts), 0)) as Match | null;
  let match = pick();
  if (offline && match?.needs_country && !match.scenario_id) {
    facts.country = (await lookupCountry()).code;
    if (facts.country) match = pick();
  }
  if (match?.scenario_id) {
    result.id = match.scenario_id;
    result.note = facts.country ? '已按出口地区选择场景' : '已按 Wi-Fi 选择场景';
  }
  return result;
}

export function currentWifi(): string {
  if (!wifiManager.isWifiActive() || !wifiManager.isConnected()) return '';
  let name = wifiManager.getLinkedInfoSync().ssid.trim();
  if (name.startsWith('"') && name.endsWith('"')) name = name.slice(1, -1);
  return ['', '<unknown ssid>', '0x'].includes(name.toLowerCase()) || /[\r\n]/.test(name) ? '' : name;
}
