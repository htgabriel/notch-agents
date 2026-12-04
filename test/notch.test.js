// Usage: node --test       Everything runs in temporary folders and free ports; this machine's installation is never touched.
const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs'), os = require('os'), path = require('path'), net = require('net');
const { spawn, spawnSync } = require('child_process');

const ROOT = path.join(__dirname, '..'), TOKEN = 'test-token';
const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'notch-'));
const freePort = () => new Promise(r => { const s = net.createServer().listen(0, '127.0.0.1', () => { const p = s.address().port; s.close(() => r(p)); }); });
let base, port, proc;

const call = (method, p, body, token = TOKEN) => fetch(base + p, {
  method, headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' }, body: body && JSON.stringify(body) });
const hook = async (id, ev, extra = {}, source = 'mac') =>
  (await call('POST', `/hook?source=${source}&host=h`, { session_id: id, hook_event_name: ev, cwd: '/home/u/shop', ...extra })).json();
const get = async id => (await (await call('GET', '/sessions')).json()).sessions.find(s => s.id === id);
const until = async f => { for (let i = 0; i < 100; i++) { const v = await f(); if (v) return v; await new Promise(r => setTimeout(r, 20)); } assert.fail('did not happen in time'); };
/** Pretends to be a connected notch app. */
async function watching(fn) {
  const ac = new AbortController();
  const r = await fetch(base + '/events', { headers: { Authorization: `Bearer ${TOKEN}` }, signal: ac.signal });
  assert.equal(r.status, 200);
  try { await fn(r); } finally { ac.abort(); }
}

before(async () => {
  port = await freePort(); base = `http://127.0.0.1:${port}`;
  proc = spawn(process.execPath, [path.join(ROOT, 'collector', 'collector.js')],
    { env: { ...process.env, NOTCH_TOKEN: TOKEN, NOTCH_PORT: String(port), NOTCH_BIND: '127.0.0.1', NOTCH_DATA: tmp(), NOTCH_CLAUDE_BIN: process.execPath } });
  await until(() => fetch(base + '/health').then(r => r.ok, () => false));
});
after(() => proc.kill());

test('rejects a missing or wrong token', async () => {
  assert.equal((await fetch(base + '/sessions')).status, 401);
  assert.equal((await call('GET', '/sessions', null, 'another-test-token')).status, 401);
});

test('follows a turn from start to finish', async () => {
  await hook('a', 'UserPromptSubmit', { prompt: 'fix the login' });
  await hook('a', 'PreToolUse', { tool_name: 'Bash', tool_input: { command: 'npm test' } });
  let s = await get('a');
  assert.deepEqual([s.status, s.project, s.lastTool.summary], ['running', 'shop', 'npm test']);
  await hook('a', 'Stop', { last_assistant_message: 'done' });
  s = await get('a');
  assert.deepEqual([s.status, s.lastMessage], ['idle', 'done']);
  assert.ok(s.idleSince);
});

test('permission: not held without a connected app; with one, waits for the decision', async () => {
  const ask = { tool_name: 'Bash', tool_input: { command: 'rm x' } };
  assert.deepEqual(await hook('b', 'PermissionRequest', ask), {});
  await watching(async () => {
    for (const behavior of ['allow', 'deny']) {
      const answer = hook('b', 'PermissionRequest', ask);
      await until(async () => (await get('b'))?.pending);
      assert.equal((await call('POST', '/sessions/b/decision', { behavior })).status, 200);
      assert.equal((await answer).hookSpecificOutput.decision.behavior, behavior);
    }
  });
  assert.equal((await call('POST', '/sessions/b/decision', { behavior: 'allow' })).status, 409);
});

test('question with options: the answer comes back in updatedInput', async () => {
  await watching(async () => {
    const answer = hook('q', 'PermissionRequest', { tool_name: 'AskUserQuestion', tool_input: { questions: [{ question: 'Color?', options: [{ label: 'Blue' }] }] } });
    const s = await until(async () => { const x = await get('q'); return x?.pending && x; });
    assert.equal(s.pending.questions[0].options[0].label, 'Blue');
    await call('POST', '/sessions/q/decision', { behavior: 'allow', answers: { 'Color?': 'Blue' } });
    assert.deepEqual((await answer).hookSpecificOutput.decision.updatedInput.answers, { 'Color?': 'Blue' });
  });
});

test('an abandoned hook (answered in the terminal) leaves the notch', async () => {
  await watching(async () => {
    const ac = new AbortController();
    const p = fetch(`${base}/hook?source=mac`, { method: 'POST', signal: ac.signal, headers: { Authorization: `Bearer ${TOKEN}` },
      body: JSON.stringify({ session_id: 'c', hook_event_name: 'PermissionRequest', tool_name: 'Bash', tool_input: {} }) }).catch(() => {});
    await until(async () => (await get('c'))?.pending);
    ac.abort(); await p;
    await until(async () => !(await get('c')).pending);
  });
});

test('stop and reply take effect on the next hook', async () => {
  await hook('d', 'UserPromptSubmit', { prompt: 'x' });
  await call('POST', '/sessions/d/stop', {});
  assert.equal((await hook('d', 'PreToolUse', { tool_name: 'Read', tool_input: {} })).continue, false);
  await hook('d', 'UserPromptSubmit', { prompt: 'y' });
  assert.equal((await (await call('POST', '/sessions/d/reply', { text: 'write the tests' })).json()).mode, 'queued');
  assert.deepEqual(await hook('d', 'Stop'), { decision: 'block', reason: 'write the tests' });
  assert.deepEqual(await hook('d', 'Stop'), {});
});

test('integration titles name sessions and fix their state', async () => {
  await hook('t1', 'UserPromptSubmit', { cwd: 'C:\\proj\\api\\src' }, 'my-pc');
  await hook('t2', 'UserPromptSubmit', { cwd: 'C:\\other' }, 'my-pc');
  await call('POST', '/titles', { source: 'my-pc', records: [
    { id: 't1', title: 'New API', status: 'running', folder: 'C:\\proj\\api' }, { id: 't2', title: 'Other', status: 'stopped', app: 'CodeDen' }] });
  assert.deepEqual([(await get('t1')).label, (await get('t1')).status], ['New API', 'running']);
  assert.deepEqual([(await get('t2')).label, (await get('t2')).status], ['Other', 'done']);
  assert.deepEqual([(await get('t1')).app, (await get('t2')).app], [undefined, 'CodeDen']);
  assert.equal((await call('POST', '/titles', {})).status, 400);
});

// MARK: installer

function setup(home, ...args) {
  const env = { ...process.env, HOME: home, USERPROFILE: home, APPDATA: path.join(home, 'AppData', 'Roaming') };
  return spawnSync(process.execPath, [path.join(ROOT, 'setup.js'), ...args, '--no-start'], { env, encoding: 'utf8' });
}
const settings = home => JSON.parse(fs.readFileSync(path.join(home, '.claude', 'settings.json'), 'utf8'));
const conf = (home, f) => path.join(home, '.config', 'notch-agents', f);

test('--join: keeps the user\'s own hooks, updates without duplicating and uninstalls cleanly', () => {
  const home = tmp();
  const mine = { model: 'opus', hooks: { Stop: [{ hooks: [{ type: 'command', command: 'echo hi' }] }] } };
  fs.mkdirSync(path.join(home, '.claude'));
  fs.writeFileSync(path.join(home, '.claude', 'settings.json'), JSON.stringify(mine));
  for (const args of [['--join', base, TOKEN, '--no-app', '--name', 'My PC'], []]) {   // the second one is the update, without options
    const r = setup(home, ...args);
    assert.equal(r.status, 0, r.stderr);
    const h = settings(home).hooks;
    assert.equal(h.Stop.length, 2);
    assert.equal(h.PermissionRequest.length, 1);
    assert.match(h.Stop[1].hooks[0].url, /source=my-pc&/);
  }
  assert.equal(setup(home, '--join', base, TOKEN, '--no-app', '--follow').status, 0);
  assert.equal(settings(home).hooks.PermissionRequest, undefined);
  assert.equal(setup(home, '--uninstall').status, 0);
  assert.deepEqual(settings(home), mine);
});

test('--join with a wrong token changes nothing', () => {
  const home = tmp();
  const r = setup(home, '--join', base, 'wrong');
  assert.equal(r.status, 1);
  assert.match(r.stderr, /rejected the token/);
  assert.deepEqual(fs.readdirSync(home), []);
});

test('an invalid settings.json is not overwritten', () => {
  const home = tmp(), file = path.join(home, '.claude', 'settings.json');
  fs.mkdirSync(path.dirname(file));
  fs.writeFileSync(file, '{ broken');
  assert.equal(setup(home, '--join', base, TOKEN, '--no-app').status, 1);
  assert.equal(fs.readFileSync(file, 'utf8'), '{ broken');
});

test('--collector: generates the token once and keeps manual edits', { skip: process.platform === 'win32' }, () => {
  const home = tmp(), file = conf(home, 'collector.env');
  assert.equal(setup(home, '--collector', '--bind', '10.0.0.5').status, 0);
  const first = fs.readFileSync(file, 'utf8');
  assert.match(first, /NOTCH_TOKEN=[0-9a-f]{48}\n/);
  assert.match(first, /NOTCH_BIND=127\.0\.0\.1,10\.0\.0\.5\n/);
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  fs.appendFileSync(file, 'NOTCH_HOLD_MS=1000\n');
  assert.equal(setup(home).status, 0);
  const second = fs.readFileSync(file, 'utf8');
  assert.ok(second.includes('NOTCH_HOLD_MS=1000') && second.includes(/NOTCH_TOKEN=\w+/.exec(first)[0]) && second.includes('10.0.0.5'));
});

test('an update keeps the accounts turned off in the app', { skip: process.platform !== 'darwin' }, () => {
  const home = tmp(), file = conf(home, 'config.json'), read = () => JSON.parse(fs.readFileSync(file, 'utf8'));
  assert.equal(setup(home, '--local', '--with', 'dot,claude-chats').status, 0);
  assert.deepEqual([read().dotStatus, read().chats], [true, true]);
  fs.writeFileSync(file, JSON.stringify({ ...read(), dotStatus: false }));
  assert.equal(setup(home).status, 0);
  assert.deepEqual([read().dotStatus, read().chats], [false, true]);
});

test('README, changelog and package.json agree on the version', () => {
  const read = f => fs.readFileSync(path.join(ROOT, f), 'utf8'), { version } = require('../package.json');
  const inReadme = [...read('README.md').matchAll(/releases\/download\/v([^/]+)\//g)].map(m => m[1]);
  assert.ok(inReadme.length);
  assert.deepEqual([...new Set(inReadme)], [version]);
  assert.match(read('CHANGELOG.md'), new RegExp(`^## ${version.replaceAll('.', '\\.')}$`, 'm'));
});

test('CodeDen: reads the database and sends titles to the collector', { skip: !hasSqlite() }, async () => {
  const home = tmp(), db = path.join(home, 'codeden.db');
  const { DatabaseSync } = require('node:sqlite');
  const d = new DatabaseSync(db);
  d.exec(`create table sessions (resume_token, title, purpose, status, worktree_path, cwd, updated_at);
          insert into sessions values ('cd1', 'CodeDen conversation', null, 'idle', null, '/x', strftime('%Y-%m-%dT%H:%M:%S','now'))`);
  d.close();
  await hook('cd1', 'UserPromptSubmit', { cwd: '/x' }, 'dev');
  const r = await new Promise(res => {
    const p = spawn(process.execPath, [path.join(ROOT, 'integrations', 'codeden', 'send.js'), '--once'],
      { env: { ...process.env, CODEDEN_DB: db, CLAUDE_DESKTOP_SESSIONS: home, NOTCH_URL: base, NOTCH_TOKEN: TOKEN, NOTCH_SOURCE: 'dev' }, stdio: 'inherit' });
    p.on('exit', res);
  });
  assert.equal(r, 0);
  const s = await get('cd1');
  assert.deepEqual([s.label, s.status, s.app], ['CodeDen conversation', 'idle', 'CodeDen']);
});
function hasSqlite() { try { require('node:sqlite'); return true; } catch { return false; } }
