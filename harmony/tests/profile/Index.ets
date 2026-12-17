import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { importProfile, loadProfile, loadSessionProfile, saveSelection } from '../Profile';
import { catalog, resource, saveScene, updateAccount, updateResource } from '../Catalog';
import { BusinessError } from '@kit.BasicServicesKit';

let stage = 'init';
const fixture = '{"lines":[{"id":"ss","type":"shadowsocks","enabled":true,"ss_server":"192.0.2.7",' +
  '"ss_port":18085,"ss_password":"fixture-only","ss_method":"aes-128-gcm"}],' +
  '"scenarios":[{"id":"split","default_line_id":"ss"}],"active_scenario_id":"split"}';

function write(path: string, data: string | ArrayBuffer): void {
  const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try { fs.writeSync(file.fd, data); } finally { fs.closeSync(file); }
}

async function checkEdits(dir: string): Promise<void> {
  const input = dir + '/input';
  write(input, '{"lines":[{"id":"direct","type":"direct","enabled":true}],'+
    '"scenarios":[{"id":"home","default_line_id":"direct"}],"active_scenario_id":"home"}');
  await importProfile(dir, input);
  stage = 'lines';
  for (const id of ['one', 'two']) {
    const line = await resource(dir, true, '');
    line.ID = id;
    line.Name = id;
    line.Enabled = true;
    line.Username = 'initial';
    line.Password = 'fixture-only';
    line.Server = id + '.example.org:443';
    await updateResource(dir, line, false);
    await updateAccount(dir, id, id, 'fixture-only');
  }
  const first = await resource(dir, true, 'one');
  first.Name = 'Updated';
  await updateResource(dir, first, false);
  const accounts = (await catalog(dir)).accounts;
  if (accounts.length !== 2 || !accounts.every(item => item.id === item.user) ||
      (await resource(dir, true, 'one')).Name !== 'Updated') throw new Error('accounts');

  stage = 'rules';
  const rule = await resource(dir, false, '');
  rule.ID = 'hosts';
  rule.Name = 'Hosts';
  rule.Domains = 'example.org';
  await updateResource(dir, rule, false);
  const edit = await resource(dir, false, 'hosts');
  edit.Name = 'Edited';
  await updateResource(dir, edit, false);
  if ((await resource(dir, false, 'hosts')).Name !== 'Edited') throw new Error('rule');

  stage = 'scenes';
  await saveScene(dir, '', [{ action: 'create', name: 'New', line_id: 'direct' }]);
  const id = (await catalog(dir)).scenarios[1].id;
  await saveScene(dir, id, [{ action: 'rename', name: 'Renamed' }]);
  if ((await catalog(dir)).scenarios[1].name !== 'Renamed') throw new Error('scene');
  await saveScene(dir, id, [{ action: 'delete' }]);
  stage = 'remove';
  await updateResource(dir, edit, true);
  for (const key of ['one', 'two']) {
    await updateResource(dir, await resource(dir, true, key), true);
  }
  const finalView = await catalog(dir);
  if (finalView.accounts.length || finalView.rules.length || finalView.scenarios.length !== 1 ||
      finalView.lines.length !== 1) throw new Error('remove');
}

async function check(dir: string): Promise<void> {
  fs.mkdirSync(dir);
  const source = dir + '/input';
  const path = dir + '/profile.v1.gcm';
  try {
    const full = fixture.padEnd(65536);
    write(source, full);
    stage = 'import';
    await importProfile(dir, source);
    stage = 'load';
    if (await loadProfile(dir) !== full) throw new Error('roundtrip');
    stage = 'selection';
    const version = (await loadSessionProfile(dir)).version;
    await saveSelection(dir, version, 1, () => true);
    await saveSelection(dir, version, 2, () => false);
    if ((await loadSessionProfile(dir)).selection !== 1) throw new Error('selection');
    stage = 'reject';
    for (const bad of [full + ' ', fixture.replace('fixture-only', ''), '{']) {
      write(source, bad);
      let rejected = false;
      try { await importProfile(dir, source); } catch { rejected = true; }
      if (!rejected || await loadProfile(dir) !== full) throw new Error('invalid replacement');
    }
    write(source, fixture);
    stage = 'import';
    await importProfile(dir, source);
    stage = 'load';
    if (await loadProfile(dir) !== fixture) throw new Error('replacement');
    if ((await loadSessionProfile(dir)).selection !== 0) throw new Error('stale selection');
    stage = 'cipher';
    const bytes = new Uint8Array(fs.statSync(path).size);
    const file = fs.openSync(path);
    try { fs.readSync(file.fd, bytes.buffer); } finally { fs.closeSync(file); }
    if (String.fromCharCode(...bytes).includes('fixture-only')) throw new Error('plaintext');
    stage = 'tamper';
    for (const index of [0, 12, bytes.length - 1]) {
      bytes[index] ^= 1;
      write(path, bytes.buffer);
      let rejected = false;
      try { await loadProfile(dir); } catch { rejected = true; }
      if (!rejected) throw new Error('tamper');
      bytes[index] ^= 1;
    }
    await checkEdits(dir);
  } finally {
    fs.rmdirSync(dir);
  }
}

@Entry
@Component
struct Index {
  @State status: string = 'Running';
  async aboutToAppear(): Promise<void> {
    try {
      await check(this.getUIContext().getHostContext()!.cacheDir + '/profile-test-' + Date.now());
      this.status = 'PROFILE_OK';
    } catch (err) {
      this.status = 'PROFILE_FAILED ' + stage + ' ' + (err as BusinessError).code;
    }
    hilog.info(0, 'XDialProfile', '%{public}s', this.status);
  }
  build() {
    Column() { Text(this.status) }
  }
}
