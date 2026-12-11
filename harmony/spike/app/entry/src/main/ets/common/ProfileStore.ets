import { fileIo } from '@kit.CoreFileKit';
import { huks } from '@kit.UniversalKeystoreKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { call, DIRECT_PROFILE, parseResult } from './CoreBridge';

export class ScenarioChoice { id: string = ''; name: string = ''; }
export class RoutingChoice extends ScenarioChoice {
  icon: string = '';
  default_line_id: string = '';
  default_subscription_id: string = '';
  bindings: RuleBinding[] = [];
}
export class RuleBinding { line_id?: string; }
export class ProfileResource extends ScenarioChoice { type: string = ''; enabled: boolean = false; }
export class VPNLine extends ProfileResource {
  vpn_server?: string;
  vpn_username?: string;
  vpn_password?: string;
  ss_server?: string;
  ss_port?: number;
  ss_method?: string;
  ss_password?: string;
}
export class ProfileRule extends ProfileResource {
  url?: string;
  format?: string;
  domains?: string[];
  cidrs?: string[];
}
export class ProfileView {
  lines: VPNLine[] = [];
  rule_sets: ProfileRule[] = [];
  active_scenario_id: string = '';
  scenarios: RoutingChoice[] = [];
}
const alias = 'xdial.profile.v1';
const tag = huks.HuksTag;
const enc = huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT;
const dec = huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT;
const base64 = new util.Base64Helper();

function options(purpose: number): huks.HuksParam[] {
  return [
    { tag: tag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
    { tag: tag.HUKS_TAG_PURPOSE, value: purpose },
    { tag: tag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
    { tag: tag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM },
    { tag: tag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE }
  ];
}

// One authenticated envelope per document. Stream input within HUKS IPC limits.
async function crypt(input: Uint8Array, nonce: Uint8Array, encrypt: boolean): Promise<Uint8Array> {
  const props = options(encrypt ? enc : dec);
  props.push({ tag: tag.HUKS_TAG_NONCE, value: nonce });
  if (!encrypt) {
    if (input.length < 16) throw new Error('配置密文不完整');
    props.push({ tag: tag.HUKS_TAG_AE_TAG, value: input.slice(-16) });
    input = input.subarray(0, input.length - 16);
  }
  const handle = (await huks.initSession(alias, { properties: props })).handle;
  const output = new Uint8Array(input.length + (encrypt ? 16 : 0));
  let offset = 0;
  try {
    for (let pos = 0; pos < input.length; pos += 32768) {
      const chunk = input.slice(pos, pos + 32768);
      const opts: huks.HuksOptions = { properties: props, inData: chunk };
      const r = pos + chunk.length === input.length ? await huks.finishSession(handle, opts) : await huks.updateSession(handle, opts);
      if (r.outData) { output.set(r.outData, offset); offset += r.outData.length; }
    }
    if (offset !== output.length) throw new Error('配置加解密失败');
    return output;
  } catch (e) {
    await huks.abortSession(handle, { properties: [] }).catch(() => {});
    throw e as Error;
  }
}

export function atomicWrite(path: string, value: string): void {
  const temp = path + '.' + util.generateRandomUUID();
  const f = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
  try {
    try {
      const bytes = new util.TextEncoder().encodeInto(value);
      let pos = 0;
      while (pos < bytes.length) {
        const written = fileIo.writeSync(f.fd, bytes.slice(pos).buffer);
        if (written <= 0) throw new Error('配置写入失败');
        pos += written;
      }
      fileIo.fsyncSync(f.fd);
    } finally { fileIo.closeSync(f); }
    fileIo.renameSync(temp, path);
  } finally { if (fileIo.accessSync(temp)) fileIo.unlinkSync(temp); }
}

export async function saveProfile(path: string, raw: string): Promise<void> {
  if (!await huks.hasKeyItem(alias, { properties: [] })) {
    await huks.generateKeyItem(alias, { properties: options(enc | dec) });
  }
  const nonce = cryptoFramework.createRandom().generateRandomSync(12).data;
  const cipher = await crypt(new util.TextEncoder().encodeInto(raw), nonce, true);
  atomicWrite(path, base64.encodeToStringSync(nonce) + '.' + base64.encodeToStringSync(cipher));
}

export async function readProfile(dir: string, filename: string = 'profile.sealed'): Promise<string> {
  const path = dir + '/' + filename;
  if (!fileIo.accessSync(path)) {
    if (filename === 'profile.sealed') return DIRECT_PROFILE;
    throw new Error('候选配置已取消');
  }
  const parts = fileIo.readTextSync(path).split('.');
  if (parts.length !== 2) throw new Error('配置密文格式无效');
  const plain = await crypt(base64.decodeSync(parts[1]), base64.decodeSync(parts[0]), false);
  return util.TextDecoder.create('utf-8').decodeWithStream(plain);
}

export async function profileAction(op: string, raw: string, arg: string): Promise<string> {
  const r = parseResult(await call('profile', op, raw, arg));
  if (!r.ok) throw new Error(r.message || '无效的 Profile');
  return r.value;
}
