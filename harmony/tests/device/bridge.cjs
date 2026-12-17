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
const draft = JSON.parse(profile);
draft.metadata = { preserve: true };
const edit = (raw, cmd, selected = 0) => native.document(raw, 'edit', JSON.stringify(cmd), selected);
const created = edit(JSON.stringify(draft), { action: 'create', name: 'Work', line_id: 'direct' });
const catalog = JSON.parse(native.document(created, 'view', '', 2));
assert.equal(catalog.selected, catalog.scenarios[1].id);
assert.equal(catalog.lines[0].id, 'direct');
const renamed = edit(created, { action: 'rename', id: 'd', name: 'Home' }, 2);
assert.equal(JSON.parse(renamed).metadata.preserve, true);
assert.equal(JSON.parse(renamed).active_scenario_id, catalog.selected);
assert.throws(() => edit(created, { action: 'delete', id: 'd' }, 1));
assert.throws(() => native.document(profile, 'view', '', 2));
assert.throws(() => native.document(profile, 'view', '', -1));
assert.throws(() => native.document('not a profile', 'import', 'local', 0));
const exported = native.document(renamed, 'export', '', 0);
assert.equal(JSON.parse(exported).xdial.requires_input, true);
native.validateProfile(native.document(exported, 'import', 'local', 0));
console.log('Harmony offline scenario editor and native transfer passed');
const line = { ID: 'ss', Type: 'shadowsocks', Name: 'Test', Server: '192.0.2.8',
  Port: '1080', Method: 'aes-128-gcm', Password: 'fixture-secret', Creating: true };
const add = native.document(profile, 'saveLine', JSON.stringify(line), 0);
const form = native.document(add, 'line', 'ss', 0);
assert.ok(!form.includes(line.Password));
const changed = native.document(add, 'saveLine', JSON.stringify({...JSON.parse(form), Name: 'Renamed'}), 0);
assert.equal(JSON.parse(changed).lines[1].ss_password, line.Password);
assert.ok(!native.document(changed, 'export', '', 0).includes(line.Password));
const rule = { ID: 'example', Name: 'Example', Type: 'manual', Creating: true, Domains: 'example.net' };
const withRule = native.document(changed, 'saveRule', JSON.stringify(rule), 0);
const bound = edit(withRule, {action: 'bind', id: 'd', rule_id: 'example', line_id: 'ss'});
native.validateProfile(bound);
assert.throws(() => native.document(bound, 'deleteLine', form, 0));
assert.throws(() => native.document(profile, 'saveRule', JSON.stringify({...rule, CIDRs: 'bad'}), 0));
console.log('Harmony resource editing and secret retention passed');
const mobile = JSON.parse(bound);
mobile.lines.push({id:'company', type:'vpn', name:'Company', vpn_server:'vpn.example.org', enabled:true});
mobile.scenarios.push({id:'work', name:'Work', default_line_id:'company', icon:'office', match_ssids:['Example']});
const offline = JSON.stringify(mobile);
native.validateProfile(offline);
const account = native.document(offline, 'account', JSON.stringify({id:'company', username:'alice', password:'secret-test'}), 0);
const projected = JSON.parse(native.document(account, 'view', '', 0));
assert.deepEqual(projected.accounts, [{id:'company', name:'Company', user:'alice'}]);
assert.equal(projected.cards[1].account,'company');
assert.equal(projected.cards[0].count,1);
assert.ok(!JSON.stringify(projected).includes('secret-test'));
assert.ok(!JSON.stringify(projected).includes('vpn.example.org'));
assert.equal(JSON.parse(native.document(account, 'pick', 'Example', 0)).scenario_id, 'work');
assert.equal(native.document(account, 'pick', 'example', 0),'null');
const wifi = native.document(account,'wifi',JSON.stringify({id:'work',ssids:'Other'}),0);
assert.equal(JSON.parse(native.document(wifi,'pick','Other',0)).scenario_id, 'work');
assert.equal(native.document(wifi,'pick','Example',0),'null');
const removed = native.document(account,'account',JSON.stringify({id:'company',username:'',password:''}),0);
assert.ok(!removed.includes('secret-test'));
assert.throws(()=>native.document(account,'account',JSON.stringify({id:'direct',username:'a',password:'b'}),0));
console.log('Harmony scene cards, automatic selection and account isolation passed');
assert.throws(() => native.egress(id, true));
assert.throws(() => native.egress(id, 'yes'));
const regional = native.document(offline, 'wifi', JSON.stringify({id:'d', ssids:'', countries:'JP US'}), 0);
const pickNetwork = (ssid, country) => JSON.parse(native.document(regional, 'pickNetwork',
  JSON.stringify({ssid, country}), 0));
assert.equal(pickNetwork('', '').needs_country, true);
assert.equal(pickNetwork('Example', 'JP').scenario_id, 'work');
assert.equal(pickNetwork('', 'JP').scenario_id, 'd');
assert.equal(pickNetwork('', 'XX'), null);
const vpnForm = JSON.parse(native.document(account, 'line', 'company', 0));
assert.equal(vpnForm.Password, '');
assert.equal(vpnForm.Username, 'alice');
assert.throws(() => native.document(account, 'saveLine', JSON.stringify({...vpnForm,Server:'changed.example.org'}), 0));
const vpnRename = native.document(account, 'saveLine', JSON.stringify({...vpnForm,Name:'Other'}), 0);
assert.equal(JSON.parse(vpnRename).lines.at(-1).vpn_password, 'secret-test');
const urlRule = { ID:'remote',Name:'Remote',Type:'url',URL:'https://example.org/rules.json',Format:'json',Creating:true,Enabled:true };
const remote = native.document(profile,'saveRule',JSON.stringify(urlRule),0);
native.validateProfile(remote);
const tmp = require('node:fs').mkdtempSync(require('node:path').join(require('node:os').tmpdir(), 'xdial-rules-'));
try {
  const list = () => JSON.parse(native.document(remote,'offline_rules',tmp,0));
  const entry = list()[0];
  assert.equal(entry.state,'missing');
  const data = Buffer.from(JSON.stringify({version:1,rules:[{domain:['example.net']}]})).toString('base64');
  const cache = key => native.document(remote,'offline_import', JSON.stringify({base:tmp,id:'remote',key,data}),0);
  assert.throws(() => cache('wrong'));
  cache(entry.cache_key);
  assert.equal(list()[0].state,'valid');
} finally { require('node:fs').rmSync(tmp,{recursive:true,force:true}); }
console.log('Harmony region, account, offline rule and probe guards passed');

const pair = JSON.parse(account);
pair.lines.push({id:'second', name:'Second', type:'vpn', enabled:true, vpn_server:'second.example.org'});
pair.scenarios.push({id:'alternate', name:'Alternate', default_line_id:'second'});
const editedPair = native.document(JSON.stringify(pair), 'account',
  JSON.stringify({id:'second', username:'bob', password:'fixture-only'}), 0);
const pairView = JSON.parse(native.document(editedPair, 'view', '', 0));
assert.deepEqual(pairView.accounts.map(a => [a.id, a.user]).sort(), [['company','alice'],['second','bob']]);
assert.ok(!JSON.stringify(pairView).includes('fixture-only'));
const ruleDraft = JSON.parse(native.document(withRule, 'rule', 'example', 0));
const updatedRule = native.document(withRule, 'saveRule', JSON.stringify({...ruleDraft,Name:'Edited'}), 0);
assert.equal(JSON.parse(native.document(updatedRule, 'rule', 'example', 0)).Name, 'Edited');
const noRule = native.document(updatedRule, 'deleteRule', JSON.stringify(ruleDraft), 0);
const noLine = native.document(noRule, 'deleteLine', form, 0);
const noScene = edit(renamed, {action:'delete', id:'d'});
assert.equal(JSON.parse(noScene).scenarios.length, 1);
assert.equal(JSON.parse(noLine).lines.length, 1);
assert.equal(JSON.parse(noLine).rule_sets?.length || 0, 0);
console.log('Harmony multi-account and resource removal passed');
