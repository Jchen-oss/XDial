import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import bridge from 'libxdialbridge.so';
import { loadSessionProfile, storeProfile } from './Profile';

export interface Choice {
  type: string;
  domains: number;
  cidrs: number;
  id: string;
  name: string;
  enabled: boolean;
}

export interface Binding {
  rule_id: string;
  line_id: string;
  partial: number;
}

export interface Scene {
  id: string;
  name: string;
  line_id: string;
  bindings: Binding[];
}

export interface Card {
  icon: string;
  target: string;
  count: number;
  account: string;
}

export class Account {
  id: string = '';
  name: string = '';
  user: string = '';
}

interface Conditions {
  ssids: string[];
  countries: string[];
}

export class Catalog {
  cards: Card[] = [];
  accounts: Account[] = [];
  conditions?: Conditions;
  lines: Choice[] = [];
  scenarios: Choice[] = [];
  rules: Choice[] = [];
  selected: string = '';
  scenario?: Scene;
}

export interface Edit {
  action: string;
  id?: string;
  name?: string;
  line_id?: string;
  rule_id?: string;
}

export function label(items: Choice[], id: string): string {
  const item = items.find((entry: Choice) => entry.id === id);
  return item?.name || id;
}

export async function catalog(dir: string, id: string = ''): Promise<Catalog> {
  const saved = await loadSessionProfile(dir);
  return JSON.parse(bridge.document(saved.profile, 'view', id, saved.selection)) as Catalog;
}

// Apply all edits in memory. A rejected binding or Wi-Fi condition must leave the
// original encrypted profile and its separately persisted selection untouched.
export async function saveScene(dir: string, id: string, edits: Edit[], ssids?: string, countries?: string): Promise<void> {
  if (!edits.length && ssids === undefined) return;
  const saved = await loadSessionProfile(dir);
  let next = saved.profile;
  let selection = saved.selection;
  let target = id;
  for (const edit of edits) {
    edit.id = target;
    next = bridge.document(next, 'edit', JSON.stringify(edit), selection);
    selection = 0;
    if (edit.action === 'create') {
      const view = JSON.parse(bridge.document(next, 'view', '', 0)) as Catalog;
      target = view.scenarios[view.scenarios.length - 1].id;
    }
  }
  if (ssids !== undefined) {
    const wifi: WifiEdit = { id: target, ssids: ssids, countries: countries };
    next = bridge.document(next, 'wifi', JSON.stringify(wifi), selection);
  }
  await storeProfile(dir, next);
}

interface AccountEdit {
  id: string;
  username: string;
  password: string;
}

interface WifiEdit {
  countries?: string;
  id: string;
  ssids: string;
}

async function changeDocument(dir: string, action: string, input: string): Promise<void> {
  const saved = await loadSessionProfile(dir);
  await storeProfile(dir, bridge.document(saved.profile, action, input, saved.selection));
}

export async function updateAccount(dir: string, id: string, username: string, password: string): Promise<void> {
  const edit: AccountEdit = { id, username, password };
  await changeDocument(dir, 'account', JSON.stringify(edit));
}

export async function exportDocument(dir: string, uri: string): Promise<void> {
  const saved = await loadSessionProfile(dir);
  const json = bridge.document(saved.profile, 'export', '', saved.selection);
  const bytes = new util.TextEncoder().encodeInto(json);
  const file = await fileIo.open(uri, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
  try {
    let offset = 0;
    while (offset < bytes.length) {
      const count = await fileIo.write(file.fd, bytes.slice(offset).buffer);
      if (count <= 0) throw new Error('short write');
      offset += count;
    }
    await fileIo.fsync(file.fd);
  } finally {
    await fileIo.close(file);
  }
}

export function directProfile(): string {
  return '{"lines":[{"id":"direct","type":"direct","name":"直连","enabled":true}],' +
    '"scenarios":[{"id":"direct","name":"直连","default_line_id":"direct"}],"active_scenario_id":"direct"}';
}

export class ResourceDraft {
  ID: string = util.generateRandomUUID();
  Type: string = 'manual';
  Enabled: boolean = true;
  Username: string = '';
  URL: string = '';
  Format: string = 'auto';
  Name: string = '';
  Server: string = '';
  Port: string = '';
  Method: string = 'aes-128-gcm';
  Password: string = '';
  Domains: string = '';
  CIDRs: string = '';
  Creating: boolean = true;
}

export async function resource(dir: string, line: boolean, id: string): Promise<ResourceDraft> {
  if (!id) {
    const draft = new ResourceDraft();
    if (line) {
      draft.Type = 'vpn';
      draft.Enabled = false;
      draft.Method = 'aes-256-gcm';
    }
    return draft;
  }
  const saved = await loadSessionProfile(dir);
  return JSON.parse(bridge.document(saved.profile, line ? 'line' : 'rule', id, 0)) as ResourceDraft;
}

export async function updateResource(dir: string, draft: ResourceDraft, remove: boolean): Promise<void> {
  const saved = await loadSessionProfile(dir);
  const action = (remove ? 'delete' : 'save') + (draft.Type === 'manual' || draft.Type === 'url' ? 'Rule' : 'Line');
  const raw = bridge.document(saved.profile, action, JSON.stringify(draft), saved.selection);
  await storeProfile(dir, raw);
}
