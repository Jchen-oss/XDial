// Exercise the real ArkTS controller with deterministic timers and OS replies.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const ts = require(process.argv[2]);
const timers = new Map();
let serial = 0, current = '', receipt = '', reply, query, view;
let processes = ['app'], starts = 0, stops = 0;
class Intent {
  current() { return current; }
  begin() { return current = String(++serial); }
  clear(id) { assert.equal(id, current); current = receipt = ''; }
  confirmed(id) { return receipt === id; }
}
class SessionChannel {
  async listen(_, fn) { reply = fn; }
  send(_, data) { query = JSON.parse(data); }
  close() {}
}
const kit = {
  Intent, SessionChannel, hilog: { info() {} },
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
  await Promise.all([host.stop(), host.stop()]);
  resolveLookup([{ processName: 'app' }]);
  await stopping;
  kit.appManager.getRunningProcessInformation = enumerate;
  assert.equal(starts, 2);
  assert.equal(stops, 1);
  assert.equal(timers.size, 0);
  answer(query);
  assert.equal(view.title, '未连接');
  await host.start();
  await tick(); // No successful connection receipt, never auto-launch.
  assert.equal(view.title, '未连接');
  assert.equal(starts, 3);
  host.close();
  console.log('Harmony session lifecycle passed');
})().catch(err => { console.error(err); process.exitCode = 1; });
