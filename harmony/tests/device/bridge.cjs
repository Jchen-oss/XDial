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
