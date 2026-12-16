const native = require(process.argv[2]);
const assert = require('node:assert/strict');
const snapshot = JSON.stringify({
  name: 'lo0', type: 'other', facts: { mtu: 16384, addresses: ['127.0.0.1/8'] }
});
for (let i = 0; i < 80; i++) {
  const id = native.create();
  assert(native.network(id, snapshot) > 0);
  assert.throws(() => native.network(id, '{'));
  assert.throws(() => native.network(id, snapshot + '\0'));
  assert.throws(() => native.network(id + 0.5, snapshot));
  assert.equal(native.network(id, ''), 0);
  native.release(id);
  assert.throws(() => native.release(id));
  assert.throws(() => native.network(id, snapshot));
}
console.log('NODE_ABI_OK 80');
const id = native.create();
assert.deepEqual(JSON.parse(native.traffic(id)), {upload_bytes: 0, download_bytes: 0});
for (const bad of [-1, 0, 0.5, NaN, Infinity, 2147483648, '1']) {
  assert.throws(() => native.start(id, bad), /invalid TUN fd/);
}
assert.throws(() => native.recover(id), /invalid active VPN handle/);
assert.throws(() => native.start(id, 1), /invalid prepared/);
assert.throws(() => native.prepare(id, '{}'), /invalid VPN parameters/);
assert.throws(() => native.prepare(id, '{'), /invalid VPN request/);
native.release(id);
assert.throws(() => native.traffic(id));
assert.throws(() => native.recover(id), /invalid active VPN handle/);
assert.throws(() => native.prepare(id, '{}'));
console.log('VPN_ABI_OK');
const profile = '{"lines":[{"id":"direct","type":"direct","enabled":true}],"scenarios":[{"id":"d","default_line_id":"direct"}],"active_scenario_id":"d"}';
native.validateProfile(profile);
for (const input of [profile + '\0', 'secret', profile + ' '.repeat(65536),
  profile.replace('"active_scenario_id":"d"', '"active_scenario_id":"missing"')]) {
  assert.throws(() => native.validateProfile(input), error => !error.message.includes('secret'));
}
for (const value of [-1, 0, 1.5, NaN, 2147483648, '1', 1]) {
  assert.throws(() => native.selectScenario(id, value), /scenario/);
}
