// Exercise the real ArkTS controller with deterministic timers and OS replies.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const ts = require(process.argv[2]);
const timers = new Map();
let serial = 0, current = '', receipt = '', reply, query, view;
let stoppingID = '';
let processes = ['app'], starts = 0, stops = 0;
class Intent {
  current() { return current; }
  stopping() { return stoppingID; }
  requestStop(id) {
    assert.equal(id, current || stoppingID);
    stoppingID = id;
    current = '';
  }
  begin() { return current = String(++serial); }
  clear(id) { assert.equal(id, current || stoppingID); stoppingID = current = receipt = ''; }
  confirmed(id) { return receipt === id; }
}
class SessionChannel {
  async listen(_, fn) { reply = fn; }
  send(_, data) { query = JSON.parse(data); }
  close() {}
}
const kit = {
  Intent, SessionChannel, Preference: {}, notify() {}, Scenarios: class { labels = []; selected = 0; },
  command: generation => ({ generation, request: String(++serial) }),
  vpnWant: (_, cmd) => cmd,
  appManager: { getRunningProcessInformation: async () => processes.map(processName => ({ processName })) },
  vpnExtension: {
    async startVpnExtensionAbility(cmd) { assert.equal(cmd.generation, current); starts++; },
    async stopVpnExtensionAbility() { assert.equal(current, ''); stops++; }
  }
};
function loadModule(name, imports) {
  const source = fs.readFileSync('harmony/app/entry/src/main/ets/' + name + '.ets', 'utf8');
  const js = ts.transpileModule(source, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  const output = {};
  new Function('exports', 'require', js)(output, () => imports);
  return output;
}
Object.assign(kit, loadModule('Diagnostics', {}));
const source = fs.readFileSync('harmony/app/entry/src/main/ets/SessionHost.ets', 'utf8');
const js = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
}).outputText;
const api = {};
new Function('exports', 'require', 'setTimeout', 'clearTimeout', js)(
  api, () => kit, (fn, delay) => { timers.set(++serial, { fn, delay }); return serial; }, id => timers.delete(id));
function tick(expectedDelay) {
  assert.equal(timers.size, 1);
  const [id, { fn, delay }] = timers.entries().next().value;
  if (expectedDelay !== undefined) assert.equal(delay, expectedDelay);
  timers.delete(id);
  return fn();
}
function answer(cmd, epoch = 3) {
  reply(JSON.stringify({ ...cmd, phase: 'connected', epoch, network: 'wifi', upload: 1, download: 2 }));
}
async function open() {
  const host = new api.SessionHost('', 'app', state => view = state);
  host.show();
  await host.open();
  return host;
}
(async () => {
  let host = await open();
  await Promise.all([host.start(), host.start()]);
  assert.equal(starts, 1);
  receipt = current;
  const first = query;
  host.hide();
  host.show();
  answer(first);
  assert.equal(view.title, '正在核对会话');
  answer(query);
  assert.equal(view.title, '已连接');
  host.close();
  host = await open();
  assert.equal(view.title, '正在核对会话');
  answer(query);
  assert.equal(view.title, '已连接');
  // Sample extension uptime, independent of UI timers and event delivery latency.
  function sample(sampledAt, upload, download, extra = {}) {
    reply(JSON.stringify({ ...query, phase: 'connected', network: 'wifi', epoch: 3,
      sampledAt, connectedAt: 1000, upload, download, ticket: 'one', notice: '',
      scenarios: { labels: ['A', 'B'], selected: 1 }, ...extra }));
  }
  tick(1000);
  sample(3662000, 100, 100, { phase: 'private-value', epoch: 9 });
  assert.equal(view.diagnostics.downloaded, '2 B');
  sample(3662000, 100, 100);
  assert.equal(view.duration, '01:01:01');
  assert.equal(view.down, '—');
  tick(1000);
  sample(3663500, 1636, 1572964);
  assert.equal(view.down, '1.0 MB/s');
  assert.equal(view.up, '1.0 KB/s');
  assert.equal(view.upBits, '8.2 kbit/s');
  assert.equal(view.downBits, '8.4 Mbit/s');
  assert.equal(view.diagnostics.network, 'Wi-Fi');
  assert.equal(view.diagnostics.epoch, 3);
  assert.equal(view.diagnostics.downloaded, '1.5 MiB');
  assert.equal(view.diagnostics.uploaded, '1.6 KiB');
  host.probe();
  assert.equal(query.probe, true);
  assert.equal(query.ticket, 'one');
  assert.equal(query.epoch, 3);
  sample(3663500, 1636, 1572964, { egress: 'pending' });
  assert.equal(view.egress, 'pending');
  const report = api.diagnosticReport({ ...view, notice: 'secret notice', egress: '192.0.2.4',
    scenarios: { selected: 1, labels: ['private scene'] } }, 'Wi-Fi');
  assert.match(report, /当前场景：第 1 个/);
  assert.match(report, /核心下载计数：1.5 MiB/);
  assert.doesNotMatch(report, /secret|private|ticket|one|192\.0\.2/);
  assert.equal(api.diagnosticReport({ title: '未连接' }, '—'), 'XDial\n系统网络：—\n会话状态：未连接');
  tick(1000);
  sample(3664500, 0, 0);
  assert.equal(view.up, '—');
  tick(1000);
  sample(3665500, 0, 0);
  assert.equal(view.down, '0.0 B/s');
  host.hide();
  assert.equal(timers.size, 0);
  assert.equal(view.connected, false);
  assert.equal(view.diagnostics, undefined);
  host.show();
  sample(3666500, 20, 30);
  assert.equal(view.down, '—');
  const old = query;
  host.select(1);
  host.select(3);
  assert.equal(query, old);
  host.select(2);
  const pickRequest = query;
  assert.equal(query.selection, 2);
  assert.equal(query.ticket, 'one');
  assert.equal(view.switching, 2);
  assert.equal(view.diagnostics, undefined);
  assert.equal(view.scenarios.selected, 1);
  host.select(2);
  assert.equal(query, pickRequest);
  sample(3667500, 100, 200, { ticket: 'two', notice: '切换失败，已保留原场景' });
  assert.equal(view.scenarios.selected, 1);
  assert.equal(view.switching, 0);
  assert.match(view.notice, /切换失败/);
  host.select(2);
  sample(3668500, 150, 300, { ticket: 'three', scenarios: { labels: ['A', 'B'], selected: 2 } });
  assert.equal(view.scenarios.selected, 2);
  assert.equal(view.up, '—');
  tick(1000);
  sample(3669500, 200, 400, { network: 'cellular', ticket: 'three' });
  assert.equal(view.diagnostics.network, '蜂窝网络');
  assert.equal(view.down, '—');
  tick(1000);
  sample(3675500, 300, 500, { network: 'cellular', ticket: 'three' });
  assert.equal(view.down, '—');
  tick(1000);
  sample(3676500, 350, 900, { network: 'cellular', ticket: 'three' });
  assert.equal(view.down, '400.0 B/s');
  assert.equal(view.up, '50.0 B/s');
  tick(1000);
  sample(3677500, 350, 900, { phase: 'waiting_network', network: 'private-value' });
  assert.equal(view.title, '等待网络');
  assert.equal(view.diagnostics.network, '—');
  assert.equal(view.diagnostics.downloaded, '—');
  assert.equal(view.scenarios.selected, 0);
  tick(10000);
  sample(3678500, 350, 900);
  assert.equal(view.downBits, '—');
  console.log('Harmony home traffic and selection passed');
  processes.push('app:vpn');
  await tick();
  answer(query, 2);
  await tick();
  assert.equal(view.title, '会话状态待确认');
  assert.equal(view.diagnostics, undefined);
  assert.equal(starts, 1);
  // A stalled OS lookup must not block foreground reconciliation indefinitely.
  const enumerate = kit.appManager.getRunningProcessInformation;
  let resolveLookup;
  kit.appManager.getRunningProcessInformation = () => new Promise(resolve => { resolveLookup = resolve; });
  await tick();
  const stalled = tick(2000);
  await tick(2000);
  assert.equal(view.title, '会话状态待确认');
  assert.equal(view.canStop, true);
  await tick(5000);
  answer(query);
  resolveLookup([{ processName: 'app' }]);
  await stalled;
  assert.equal(view.title, '已连接');
  assert.equal(starts, 1);

  // Hiding cancels the lookup deadline and discards its eventual result.
  await tick();
  const hidden = tick();
  host.hide();
  assert.equal(timers.size, 0);
  resolveLookup([{ processName: 'app' }]);
  await hidden;
  assert.equal(starts, 1);
  kit.appManager.getRunningProcessInformation = enumerate;
  host.show();
  answer(query);
  processes.pop();
  await tick();
  await tick();
  assert.equal(starts, 2);
  answer({ ...query, generation: first.generation });
  assert.equal(view.title, '正在核对会话');
  answer(query);
  // A manual stop wins even if the process list arrives after it.
  kit.appManager.getRunningProcessInformation = () => new Promise(resolve => { resolveLookup = resolve; });
  await tick();
  const stopping = tick();
  const staleLookup = resolveLookup;
  await Promise.all([host.stop(), host.stop()]);
  staleLookup([{ processName: 'app' }]);
  await stopping;
  assert.equal(view.title, '正在断开');
  await tick(2000);
  assert.equal(view.title, '断开结果待确认');
  assert.equal(view.canStart, false);
  answer(query);
  assert.equal(view.title, '断开结果待确认');
  host.close();
  resolveLookup([{ processName: 'app' }]);
  processes.push('app:vpn');
  kit.appManager.getRunningProcessInformation = enumerate;
  assert.equal(starts, 2);
  assert.equal(stops, 1);
  host = await open();
  assert.equal(view.title, '断开结果待确认');
  assert.equal(view.canStart, false);
  assert.equal(view.canStop, true);
  processes.pop();
  await tick(1500);
  assert.equal(stoppingID, '');
  assert.equal(timers.size, 0);
  answer(query);
  assert.equal(view.title, '未连接');
  await host.start();
  await tick(); // No successful connection receipt, never auto-launch.
  assert.equal(view.title, '未连接');
  assert.equal(starts, 3);
  host.recoverExtension = false;
  await host.start();
  receipt = current;
  answer(query);
  await tick();
  await tick();
  assert.equal(view.title, '未连接');
  assert.equal(starts, 4);
  host.close();
  console.log('Harmony session lifecycle passed');

  const scene = fs.readFileSync('harmony/app/entry/src/main/ets/vpn/ScenarioSession.ets', 'utf8');
  let attempts = 0, commits = 0, fail = true;
  kit.util = { generateRandomUUID: () => String(++serial) };
  kit.default = { selectScenario() {
    if (fail) throw Error('candidate');
    commits++;
  } };
  kit.saveSelection = async () => {
    if (++attempts !== 3) throw Error('disk');
  };
  const compiled = ts.transpileModule(scene, {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText;
  new Function('exports', 'require', 'setTimeout', 'clearTimeout', compiled)(
    api, () => kit, (fn, delay) => { timers.set(++serial, { fn, delay }); return serial; }, id => timers.delete(id));
  const session = new api.ScenarioSession();
  session.view = { selected: 1, labels: ['A', 'B'] };
  const pick = (selection, ticket = session.ticket) =>
    session.select({ ticket, selection }, 1, '', () => true, () => {});
  pick(2);
  assert.equal(session.view.selected, 1);
  assert.match(session.status(), /切换失败/);
  assert.equal(attempts, 0);
  fail = false;
  const ticket = session.ticket;
  pick(2);
  await Promise.resolve();
  assert.equal(session.view.selected, 2);
  assert.match(session.status(), /保存失败/);
  pick(1, ticket);
  assert.equal(commits, 1);
  await tick(5000);
  await tick(5000);
  assert.equal(session.status(), '');
  assert.equal(commits, 1);
  pick(1);
  await Promise.resolve();
  session.close();
  assert.equal(timers.size, 0);
  console.log('Harmony scenario persistence passed');
})().catch(err => { console.error(err); process.exitCode = 1; });

// Reload the module against the same directory, as on a cold UI restart.
function testSettings() {
  const dir = fs.mkdtempSync(require('node:path').join(require('node:os').tmpdir(), 'xdial-display-'));
  const fileIo = {
    OpenMode: fs.constants, accessSync: fs.existsSync, readTextSync: path => fs.readFileSync(path, 'utf8'),
    openSync: path => ({ fd: fs.openSync(path, 'w') }), writeSync: fs.writeSync, fsyncSync: fs.fsyncSync,
    closeSync: file => fs.closeSync(file.fd), renameSync: fs.renameSync, unlinkSync: fs.unlinkSync
  };
  const reload = () => loadModule('DisplaySettings', { fileIo, util: { TextEncoder: class { encodeInto(s) { return Buffer.from(s); } } } });
  try {
    const settings = reload();
    assert.equal(settings.readMode(dir), 'bytes');
    for (const value of ['hidden', 'bits', 'bytes']) {
      settings.saveMode(dir, value);
      assert.equal(reload().readMode(dir), value);
    }
    for (const op of ['writeSync', 'fsyncSync', 'renameSync']) {
      const original = fileIo[op];
      fileIo[op] = () => {
        if (op === 'writeSync') return 1;
        throw new Error('storage unavailable');
      };
      assert.throws(() => settings.saveMode(dir, 'bits'));
      fileIo[op] = original;
      assert.deepEqual(fs.readdirSync(dir), ['speed-mode.v1']);
      assert.equal(settings.readMode(dir), 'bytes');
    }
    for (const key of Object.values(settings.Preference)) {
      const initial = key === settings.Preference.Recover || key === settings.Preference.Automatic || key === settings.Preference.Network;
      assert.equal(settings.readFlag(dir, key), initial);
      settings.saveFlag(dir, key, !initial);
      assert.equal(reload().readFlag(dir, key), !initial);
    }
    const language = () => loadModule('Language', { fileIo, writeSetting: settings.writeSetting,
      i18n: { System: { getSystemLanguage: () => 'en-US' } } });
    assert.equal(language().readLanguage(dir), 'en');
    language().writeLanguage(dir, 'zh');
    assert.equal(language().readLanguage(dir), 'zh');
    const locationStore = loadModule('LocationScenes', {fileIo, writeSetting: settings.writeSetting});
    const places = [{scenarioID:'场景', latitude:10, longitude:20}];
    locationStore.writePlaces(dir, places);
    assert.deepEqual(locationStore.readPlaces(dir),places);
    fs.writeFileSync(dir + '/speed-mode.v1', 'unknown');
    assert.throws(() => settings.readMode(dir));
    settings.saveMode(dir, 'bits');
    assert.equal(reload().readMode(dir), 'bits');
  } finally {
    fs.rmSync(dir, { recursive: true });
  }
}

function testRedaction() {
  const logs = [];
  const logger = loadModule('vpn/RecoveryLog', { hilog: { info: (...args) => logs.push(args) } });
  const secret = 'private-value';
  logger.record(secret, secret, 42, secret, 3, secret);
  logger.record(secret, 'check', 42, 'connected', secret, secret);
  assert.equal(logs.length, 0);
  logger.record(secret, secret, 42, 'connected', 3, secret);
  logger.record(secret, 'stop', 42);
  assert.equal(logs.length, 2);
  assert.deepEqual(logs[0].slice(3), ['connected', 3]);
  assert.deepEqual(logs[1].slice(3), ['stop']);
  assert.ok(!JSON.stringify(logs).includes(secret));
  for (const invalid of [secret, -1, 1.5, Number.MAX_SAFE_INTEGER + 1]) {
    assert.equal(kit.trafficTotal(invalid), '—');
  }
}
testSettings();
testRedaction();
console.log('Harmony settings persistence and diagnostic redaction passed');

const layout = loadModule('HomeLayout', {});
assert.equal(layout.splitHome(834, 1194), false);
assert.equal(layout.splitHome(900, 1200), true);
assert.equal(layout.splitHome(780, 390), true);
// iOS HomeLayout.resolve uses viewport geometry alone, including both clamps.
assert.equal(layout.dialSize(320, 568), 160);
assert.equal(layout.dialSize(390, 750), 195);
assert.equal(layout.dialSize(390, 800), 208);
assert.equal(layout.dialSize(390, 844), 216);
assert.equal(layout.dialSize(800, 600), 216);
assert.equal(layout.dialSize(744, 1000), 230);
assert.equal(layout.dialSize(852, 393), 170);
assert.equal(layout.dialSize(834, 1194), 256);
assert.equal(layout.dialSize(1194, 834), 834 * 0.31);
assert.equal(layout.homeInset(390, 844), 20);
assert.equal(layout.homeInset(852, 393), 32);
assert.equal(layout.homeInset(834, 1194), 36);
console.log('Harmony adaptive phone and tablet layout passed');

const wifi = { isWifiActive: () => true, isConnected: () => true, getLinkedInfoSync: () => ({ ssid: '"Office"' }) };
const auto = loadModule('Automatic', { default: wifi });
assert.equal(auto.currentWifi(), 'Office');
for (const ssid of ['<unknown ssid>', '0x', '', 'a\nb']) {
  wifi.getLinkedInfoSync = () => ({ ssid });
  assert.equal(auto.currentWifi(), '');
}
wifi.isConnected = () => false;
wifi.getLinkedInfoSync = () => assert.fail('must not read disconnected SSID');
assert.equal(auto.currentWifi(), '');
console.log('Harmony Wi-Fi draft selection passed');

async function sceneTransaction() {
  const writes = [], calls = [];
  const doc = loadModule('Catalog', {
    loadSessionProfile: async () => ({ profile: 'original', selection: 2 }),
    storeProfile: async (_, value) => writes.push(value),
    default: { document: (raw, action, input, selection) => {
      if (action === 'view') return JSON.stringify({ scenarios: [{ id: 'old' }, { id: 'new' }] });
      const cmd = JSON.parse(input);
      calls.push([cmd.action || action, cmd.id, selection]);
      if (cmd.ssids === 'duplicate') throw new Error('conflict');
      return raw + '-' + (cmd.action || action);
    } }
  });
  await assert.rejects(doc.saveScene('', 'old', [{ action: 'rename', name: 'A' }], 'duplicate'));
  assert.deepEqual(writes, []);
  calls.length = 0;
  await doc.saveScene('', '', [{ action: 'create', name: 'B', line_id: 'direct' },
    { action: 'bind', rule_id: 'r', line_id: 'line' }], 'Office');
  assert.deepEqual(calls, [['create', '', 2], ['bind', 'new', 0], ['wifi', 'new', 0]]);
  assert.deepEqual(writes, ['original-create-bind-wifi']);
  await doc.saveScene('', 'old', []);
  assert.equal(writes.length, 1);
  console.log('Harmony scene draft commit and rollback passed');
}
sceneTransaction().catch(error => { console.error(error); process.exitCode = 1; });

const places = loadModule('LocationScenes', {});
const fix = {latitude: 0, longitude: 0, timeStamp: 50000, accuracy: 10};
const records = [{scenarioID:'origin',latitude:0,longitude:0}];
assert.equal(places.validFix(fix, 51000),true);
assert.equal(places.validFix(fix,120000),false);
assert.equal(places.validFix({...fix, accuracy:101},51000),false);
assert.equal(places.matchPlace(records,fix,''),'origin');
const edge = {...fix, latitude:0.0027};
assert.equal(places.matchPlace(records,edge,''),'');
assert.equal(places.matchPlace(records,edge,'origin'),'origin');
assert.equal(places.matchPlace(records,{...fix, latitude:0.003},'origin'),'');
const country = loadModule('Country', {});
assert.equal(country.parseAppleReply('US\n'),'US');
assert.equal(country.parseCloudflareTrace('loc=xx'),'');
assert.equal(country.parseCloudflareTrace('loc=de'),'DE');
const guard = new country.SwitchGuard();
guard.note('a', 100);
assert.equal(guard.allows('a', true, 110),false);
assert.equal(guard.allows('a', true, 600101),true);
console.log('Harmony place radius, accuracy, region and cooldown passed');

async function bundledSeed() {
  let saved, reads = 0;
  const seed = { format: 'xdial-mobile-seed', schema_version: 1,
    region_scenarios: { JP: 'a' }, profile: { scenarios: [{ id: 'a' }] } };
  const ctx = { filesDir: 'private', resourceManager: {
    getRawFileContentSync(path) {
      assert.equal(path, 'PrivateConfig/Seed.json');
      reads++;
      return Buffer.from(JSON.stringify(seed));
    }
  } };
  const init = enabled => loadModule('Seed', { ENTERPRISE: enabled,
    util: { TextDecoder: { create: () => ({ decodeToString: bytes => bytes.toString() }) } },
    hasProfile: () => !!saved, storeProfile: async (_, data) => { saved = JSON.parse(data); }
  }).initializeSeed(ctx);
  await init(false);
  assert.equal(reads, 0);
  await init(true);
  assert.deepEqual(saved, { ...seed.profile, region_scenarios: seed.region_scenarios });
  saved.scenarios[0].id = 'edited';
  await init(true);
  assert.equal(reads, 1);
  assert.equal(saved.scenarios[0].id, 'edited');
  saved = undefined;
  seed.schema_version = 2;
  await assert.rejects(init(true));
  assert.equal(saved, undefined);
  console.log('Harmony seed isolation and upgrade preservation passed');
}

async function backgroundPrompt() {
  let shown = true, granted = false, settings = 0;
  const manager = {
    checkAccessTokenSync: (_, name) => granted || !name.endsWith('_BACKGROUND') ? 0 : -1,
    requestPermissionsFromUser: async () => ({ dialogShownResults: [shown] }),
    requestPermissionOnSetting: async () => { settings++; granted = true; }
  };
  const geo = loadModule('LocationScenes', { abilityAccessCtrl: {
    createAtManager: () => manager, GrantStatus: { PERMISSION_GRANTED: 0 }
  } });
  const ctx = { applicationInfo: { accessTokenId: 1 } };
  assert.equal(await geo.requestLocation(ctx, true), false);
  assert.equal(settings, 0);
  shown = false;
  assert.equal(await geo.requestLocation(ctx, true), true);
  assert.equal(await geo.requestLocation(ctx, true), true);
  assert.equal(settings, 1);
  console.log('Harmony background permission prompt passed');
}
Promise.all([bundledSeed(), backgroundPrompt()]).catch(error => { console.error(error); process.exitCode = 1; });
