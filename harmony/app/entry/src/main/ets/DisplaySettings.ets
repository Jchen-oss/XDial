import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';

export enum SpeedMode {
  Bytes = 'bytes',
  Bits = 'bits',
  Hidden = 'hidden'
}

const FILE = '/speed-mode.v1';

export function readMode(dir: string): SpeedMode {
  const path = dir + FILE;
  if (!fileIo.accessSync(path)) return SpeedMode.Bytes;
  const value = fileIo.readTextSync(path);
  switch (value) {
    case SpeedMode.Bytes: return SpeedMode.Bytes;
    case SpeedMode.Bits: return SpeedMode.Bits;
    case SpeedMode.Hidden: return SpeedMode.Hidden;
    default: throw new Error('invalid speed mode');
  }
}

// A single UI writer. Publish the new value only after a complete write.
export function saveMode(dir: string, mode: SpeedMode): void {
  writeSetting(dir + FILE, mode);
}

export enum Preference {
  Location = '/pref-location-scenes',
  Network = '/recover-network.v1',
  Automatic = '/automatic-scene.v1',
  DropNotice = '/notify-drop.v1',
  SceneNotice = '/notify-scene.v1',
  Launch = '/connect-on-launch.v1',
  Recover = '/recover-extension.v1'
}

export function readFlag(dir: string, key: Preference): boolean {
  const path = dir + key;
  if (!fileIo.accessSync(path)) return key === Preference.Network || key === Preference.Recover || key === Preference.Automatic;
  return fileIo.readTextSync(path) === '1';
}

export function saveFlag(dir: string, key: Preference, enabled: boolean): void {
  writeSetting(dir + key, enabled ? '1' : '0');
}

export function writeSetting(path: string, mode: string): void {
  const tmp = path + '.tmp';
  const file = fileIo.openSync(tmp, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
  try {
    try {
      if (fileIo.writeSync(file.fd, mode) !== new util.TextEncoder().encodeInto(mode).length) throw new Error('incomplete setting');
      fileIo.fsyncSync(file.fd);
    } finally {
      fileIo.closeSync(file);
    }
    fileIo.renameSync(tmp, path);
  } catch {
    if (fileIo.accessSync(tmp)) fileIo.unlinkSync(tmp);
    throw new Error('cannot save setting');
  }
}
