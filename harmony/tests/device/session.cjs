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
  Intent, SessionChannel, Scenarios: class {}, hilog: { info() {} },
  command: generation => ({ generation, request: String(++serial) }),
  vpnWant: (_, cmd) => cmd,
  appManager: { getRunningProcessInformation: async () => processes.map(processName => ({ processName })) },
  vpnExtension: {
    async startVpnExtensionAbility(cmd) { assert.equal(cmd.generation, current); starts++; },
    async stopVpnExtensionAbility() { assert.equal(current, ''); stops++; }
  }
};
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
  processes.push('app:vpn');
  await tick();
  answer(query, 2);
  await tick();
  assert.equal(view.title, '会话状态待确认');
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
