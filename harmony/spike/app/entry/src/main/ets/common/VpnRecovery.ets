import { Want } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { vpnExtension } from '@kit.NetworkKit';
import { process, util } from '@kit.ArkTS';
import { appendStatus, call, collectNetwork } from './CoreBridge';

function intentPath(dir: string): string { return dir + '/vpn-request'; }
function ownerPath(dir: string, token: string): string { return dir + '/vpn-owner-' + token; }

export function requested(dir: string): string {
  try { return fileIo.readTextSync(intentPath(dir)); } catch (e) { return ''; }
}

function write(path: string, value: string): void {
  const file = fileIo.openSync(path, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try { fileIo.writeSync(file.fd, value); } finally { fileIo.closeSync(file); }
}

export function beginRequest(dir: string): string {
  const token = util.generateRandomUUID();
  write(intentPath(dir), token);
  return token;
}

export function endRequest(dir: string, token: string): void {
  if (!token) return;
  if (requested(dir) === token) fileIo.unlinkSync(intentPath(dir));
  const candidate = dir + '/candidate-' + token;
  if (fileIo.accessSync(candidate)) fileIo.unlinkSync(candidate);
  const owner = ownerPath(dir, token);
  if (fileIo.accessSync(owner)) fileIo.unlinkSync(owner);
}

export function acknowledge(dir: string, token: string): void {
  if (requested(dir) === token) write(ownerPath(dir, token), process.pid.toString());
}

export function vpnWant(bundle: string, token: string): Want {
  return { bundleName: bundle, abilityName: 'XDialVpnAbility', parameters: { profile: 'direct', request: token } };
}

// Lives in the application process so reclaiming the VPN extension also
// releases its PID while the outstanding user request remains observable.
export function watchRecovery(dir: string, bundle: string): () => void {
  let closed = false;
  let timer = -1;
  const poll = async (): Promise<void> => {
    let delay = 1000;
    try {
      const token = requested(dir);
      if (token && fileIo.accessSync(ownerPath(dir, token))) {
        const facts = collectNetwork();
        const network = facts.ifname && facts.dns.length ? JSON.stringify([facts.ifname, facts.dns]) : '';
        const deadPid = await call('recovery_attempt', ownerPath(dir, token), network);
        if (/^[0-9]+$/.test(deadPid) && !closed && requested(dir) === token) {
          appendStatus(dir, '[host] restarting VPN after exit of pid=' + deadPid);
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
  return (): void => { closed = true; clearTimeout(timer); };
}
