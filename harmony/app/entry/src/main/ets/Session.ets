import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { Want } from '@kit.AbilityKit';

export const QUERY = 'xdial.VPN_QUERY';
export const REPLY = 'xdial.VPN_REPLY';

export interface Request {
  generation: string;
  request: string;
}

export interface Snapshot extends Request {
  phase: string;
  epoch: number;
  network: string;
  upload: number;
  download: number;
}

export function command(generation: string): Request {
  return { generation: generation, request: util.generateRandomUUID() };
}

export function vpnWant(bundle: string, cmd: Request): Want {
  return { bundleName: bundle, abilityName: 'XDialVpnAbility',
    parameters: { generation: cmd.generation, request: cmd.request } };
}

// The UI alone writes desired intent. A per-generation receipt survives abrupt
// process loss, but a normal extension shutdown retires only its own receipt.
export class Intent {
  private dir: string;
  constructor(dir: string) { this.dir = dir; }

  current(): string {
    const path = this.dir + '/vpn-intent';
    if (!fileIo.accessSync(path)) return '';
    const value = fileIo.readTextSync(path);
    return /^[0-9a-fA-F-]{36}$/.test(value) ? value : '';
  }

  begin(): string {
    const id = util.generateRandomUUID();
    const path = this.dir + '/vpn-intent';
    const tmp = path + '.' + id;
    try {
      const f = fileIo.openSync(tmp, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
      try {
        if (fileIo.writeSync(f.fd, id) !== id.length) throw new Error('intent write failed');
        fileIo.fsyncSync(f.fd);
      } finally { fileIo.closeSync(f); }
      fileIo.renameSync(tmp, path);
    } finally {
      if (fileIo.accessSync(tmp)) fileIo.unlinkSync(tmp);
    }
    return id;
  }

  clear(id: string): void {
    if (id && this.current() === id) fileIo.unlinkSync(this.dir + '/vpn-intent');
    this.retire(id);
  }

  confirmed(id: string): boolean {
    return !!id && fileIo.accessSync(this.dir + '/vpn-active-' + id);
  }

  confirm(id: string): void {
    if (!id || this.current() !== id) throw new Error('session cancelled');
    const f = fileIo.openSync(this.dir + '/vpn-active-' + id, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
    fileIo.closeSync(f);
  }

  retire(id: string): void {
    if (this.confirmed(id)) fileIo.unlinkSync(this.dir + '/vpn-active-' + id);
  }
}
