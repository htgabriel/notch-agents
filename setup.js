#!/usr/bin/env node
// The notch-agents installer for macOS, Linux and Windows. Runs through npx (the released package) or, in a clone,
// through install.sh and install.ps1.
const fs = require('fs'), os = require('os'), path = require('path'), crypto = require('crypto');
const { spawnSync } = require('child_process');
const { parseArgs } = require('util');
const hooks = require('./hooks/install-hooks.js');

const { version } = require('./package.json');
const PACKAGED = !fs.existsSync(path.join(__dirname, 'install.sh'));   // the package doesn't bring install.sh
const PACKAGE_URL = `https://github.com/htgabriel/notch-agents/releases/download/v${version}/notch-agents.tgz`;

const HELP = `Notch Agents ${version}
Usage: ${PACKAGED ? `npx ${PACKAGE_URL} [options]` : 'install.sh [options]        (on Windows: install.ps1 [options])'}

  no options             Mac: installs everything on this Mac (collector, hooks and notch app).
                         If already installed, updates it and keeps your previous choices.
  --local                goes back to this-Mac-only mode
  --collector            installs the collector on this machine (Mac or Linux), reachable by the others
  --join URL TOKEN       connects this machine to an existing collector

  --bind IP              IP the collector listens on, besides 127.0.0.1 (default: Tailscale's, if any)
  --port N               collector port (default: 8787)
  --name NAME            this machine's name in the notch (default: the computer's name)
  --follow               only watch: permission requests don't go through the notch
  --with LIST            comma-separated extras: codeden, claude-chats, dot
  --no-app               doesn't install the notch app (a Mac that only sends sessions)
  --no-start             writes the files but doesn't touch services or the app
  --uninstall            removes hooks, services and app from this machine
  --version
  --help`;

const MAC = process.platform === 'darwin', WIN = process.platform === 'win32', LINUX = process.platform === 'linux';
const HOME = os.homedir();
const CONF = path.join(HOME, '.config', 'notch-agents');
const SHARE = path.join(HOME, '.local', 'share', 'notch-agents');
const EXTRAS = ['codeden', 'claude-chats', 'dot'];
const ID = 'io.github.htgabriel.notch-agents';

const say = m => console.log(`• ${m}`);
const warn = m => console.log(`! ${m}`);
const die = m => { console.error(`Error: ${m}`); process.exit(1); };
const run = (cmd, ...args) => spawnSync(cmd, args, { encoding: 'utf8', windowsHide: true });
const readJson = f => { try { return JSON.parse(fs.readFileSync(f, 'utf8')); } catch { return null; } };
function write(file, text, mode = 0o600) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text, { mode });
  fs.chmodSync(file, mode);   // writeFile's `mode` doesn't apply to files that already existed
}
const writeJson = (f, o) => write(f, JSON.stringify(o, null, 2) + '\n');

// MARK: services (launchd, systemd user units, Windows Startup folder)

const xml = s => s.replace(/[&<>]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;' })[c]);
const unitOf = name => `notch-agents-${name}`;
function serviceFile(name) {
  if (MAC) return path.join(HOME, 'Library', 'LaunchAgents', `${ID}.${name}.plist`);
  if (LINUX) return path.join(HOME, '.config', 'systemd', 'user', `${unitOf(name)}.service`);
  return path.join(process.env.APPDATA || path.join(HOME, 'AppData', 'Roaming'), 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'Startup', `${unitOf(name)}.vbs`);
}
function stopService(name, live = true) {
  const file = serviceFile(name);
  if (!fs.existsSync(file)) return;
  if (!live) return fs.rmSync(file);
  if (MAC) run('launchctl', 'bootout', `gui/${process.getuid()}/${ID}.${name}`);
  else if (LINUX) run('systemctl', '--user', 'disable', '--now', unitOf(name));
  else run('powershell', '-NoProfile', '-Command',
    `Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object { $_.CommandLine -like '*${name}.env*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }`);
  fs.rmSync(file);
}
/** Keeps `node script` running, with the variables from ~/.config/notch-agents/<name>.env. */
function startService(name, script, start) {
  const envFile = path.join(CONF, `${name}.env`), file = serviceFile(name);
  const argv = [process.execPath, `--env-file=${envFile}`, script];
  stopService(name, start);
  if (MAC) {
    const log = path.join(HOME, 'Library', 'Logs', `${unitOf(name)}.log`);
    write(file, `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>${ID}.${name}</string>
  <key>ProgramArguments</key><array>${argv.map(a => `<string>${xml(a)}</string>`).join('')}</array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>${xml(log)}</string>
  <key>StandardErrorPath</key><string>${xml(log)}</string>
</dict></plist>
`, 0o644);
    if (!start) return;
    // bootout finishes in the background; retrying covers the gap
    for (let i = 0; i < 10; i++) {
      if (run('launchctl', 'bootstrap', `gui/${process.getuid()}`, file).status === 0) return;
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 500);
    }
    die(`launchd rejected ${file}`);
  }
  if (LINUX) {
    write(file, `[Unit]
Description=notch-agents (${name})

[Service]
ExecStart=${argv.map(a => `"${a.replace(/%/g, '%%')}"`).join(' ')}
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
`, 0o644);
    if (!start) return;
    run('systemctl', '--user', 'daemon-reload');
    const r = run('systemctl', '--user', 'enable', '--now', unitOf(name));
    if (r.status !== 0) die(`systemd couldn't start ${unitOf(name)}: ${(r.stderr || r.error?.message || '').trim()}`);
    if (run('loginctl', 'enable-linger', os.userInfo().username).status !== 0)
      warn(`Run "sudo loginctl enable-linger ${os.userInfo().username}" to keep the service running after you log out.`);
    return;
  }
  const cmd = argv.map(a => `""${a}""`).join(' ');
  write(file, `\uFEFFCreateObject("WScript.Shell").Run "${cmd}", 0, False\r\n`);
  fs.writeFileSync(file, fs.readFileSync(file, 'utf8'), 'utf16le');   // wscript only reads accented characters in UTF-16
  if (start) run('wscript', file);
}

// MARK: steps

async function check(url, token) {
  let r;
  try { r = await fetch(`${url}/sessions`, { headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(8000) }); }
  catch (e) { return `couldn't reach ${url} (${e.cause?.code || e.name})`; }
  return r.ok ? null : r.status === 401 ? 'the collector rejected the token' : `the collector answered ${r.status}`;
}
async function waitFor(url, token) {
  let err;
  for (let i = 0; i < 20; i++) { if (!(err = await check(url, token))) return; await new Promise(r => setTimeout(r, 500)); }
  die(`the collector didn't come up: ${err}`);
}
function tailscaleIp() {
  for (const bin of ['tailscale', '/Applications/Tailscale.app/Contents/MacOS/Tailscale']) {
    const ip = (run(bin, 'ip', '-4').stdout || '').trim().split('\n')[0];
    if (/^\d+\.\d+\.\d+\.\d+$/.test(ip)) return ip;
  }
  return null;
}
const readEnv = f => { try { return Object.fromEntries(fs.readFileSync(f, 'utf8').split('\n').filter(l => /^\w+=/.test(l)).map(l => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1).trim()])); } catch { return {}; } };
/** Replaces only the given keys; whatever you wrote in the file by hand stays. */
function mergeEnv(file, vars) {
  const all = { ...readEnv(file), ...vars };
  write(file, Object.entries(all).map(([k, v]) => `${k}=${v}`).join('\n') + '\n');
}

function uninstall(live) {
  const state = path.join(CONF, 'install.json'), prev = readJson(state);
  for (const name of ['collector', 'codeden']) stopService(name, live);
  hooks.apply({ remove: true });
  if (MAC && live && prev && !prev.noApp) run('/bin/zsh', path.join(__dirname, 'app', 'install.sh'), 'uninstall');
  fs.rmSync(SHARE, { recursive: true, force: true });
  fs.rmSync(state, { force: true });
  say('Removed. Configuration and history were kept in:');
  say(`  ${CONF}`);
  say(`  ${path.join(HOME, '.notch-agents')}`);
}

async function main() {
  const [major, minor] = process.versions.node.split('.').map(Number);
  if (major < 20 || (major === 20 && minor < 6)) die(`Node ${process.versions.node} is too old; install 20.6 or newer: https://nodejs.org`);
  const argv = process.argv.slice(2);
  // --join takes two values, which parseArgs doesn't support
  let join = null;
  const j = argv.indexOf('--join');
  if (j >= 0) { const [, url, token] = argv.splice(j, 3); if (!url || !token || token.startsWith('--')) die('usage: --join URL TOKEN'); join = { url, token }; }
  let o;
  try {
    const b = { type: 'boolean' }, s = { type: 'string' };
    o = parseArgs({ args: argv, options: { local: b, collector: b, bind: s, port: s, name: s, follow: b, with: s, 'no-app': b, 'no-start': b, uninstall: b, version: b, help: b } }).values;
  } catch (e) { die(`${e.message}\n\n${HELP}`); }
  if (o.help) return console.log(HELP);
  if (o.version) return console.log(version);
  if (!MAC && !LINUX && !WIN) die(`unsupported system: ${process.platform}`);
  if (o.uninstall) return uninstall(!o['no-start']);
  if (!!join + !!o.collector + !!o.local > 1) die('choose only one: --local, --collector or --join');
  if (o.local && !MAC) die('--local is Mac-only');

  // Without a mode this is an update: last time's choices apply. With a mode, start from scratch.
  const fresh = join || o.collector || o.local;
  const stateFile = path.join(CONF, 'install.json'), appFile = path.join(CONF, 'config.json');
  const prev = (!fresh && readJson(stateFile)) || {}, appConf = readJson(appFile) || {};
  const legacy = MAC && !fresh && !prev.mode && appConf.token && appConf.url && !/\/\/(127\.0\.0\.1|localhost)\b/.test(appConf.url);
  if (legacy) Object.assign(prev, { mode: 'join', url: appConf.url, token: appConf.token });
  const mode = join ? 'join' : o.collector ? 'collector' : o.local ? 'local' : prev.mode || (MAC ? 'local' : null);
  if (!mode) die(`the notch app is Mac-only. On this machine, use --collector or --join.\n\n${HELP}`);
  if (mode === 'collector' && WIN) die('the collector runs on Mac or Linux; on Windows, use --join');

  const asked = (o.with || '').split(',').map(x => x.trim()).filter(Boolean);
  const extras = [...new Set([...(prev.extras || []), ...asked])];
  const bad = extras.filter(x => !EXTRAS.includes(x));
  if (bad.length) die(`unknown extra: ${bad.join(', ')} (options: ${EXTRAS.join(', ')})`);
  if (!MAC && extras.some(x => x !== 'codeden')) die('claude-chats and dot belong to the notch app: install them on the Mac');
  if (extras.includes('codeden') && (major < 22 || (major === 22 && minor < 13))) die(`the CodeDen integration needs Node 22.13 or newer (found: ${process.versions.node})`);

  const app = MAC && !(o['no-app'] ?? prev.noApp);
  const follow = o.follow ?? prev.follow ?? false;
  const start = !o['no-start'];
  // "mac" is the Mac running the app; "vps" is the collector's machine; the others use their own name.
  const name = (o.name || prev.name || os.hostname().split('.')[0]).toLowerCase().replace(/[^a-z0-9-]+/g, '-').replace(/^-+|-+$/g, '') || 'machine';
  const source = app || mode === 'local' ? 'mac' : mode === 'join' ? name : 'vps';
  if (source === name && ['mac', 'vps', 'chat', 'codex', 'chatgpt', 'dot', 'cloud'].includes(name)) die(`"${name}" is a reserved name; choose another with --name`);

  let url, token, shared = null;
  if (mode === 'join') {
    ({ url, token } = join || prev);
    url = url.replace(/\/+$/, '');
    if (!/^https?:\/\//.test(url)) die('the URL must start with http:// or https://');
    const err = await check(url, token);
    if (err) die(`${err}. Nothing was changed.`);
    stopService('collector', start);
  } else {
    const envFile = path.join(CONF, 'collector.env'), env = readEnv(envFile);
    const port = o.port || env.NOTCH_PORT || '8787';
    if (!/^\d{1,5}$/.test(port)) die('invalid port');
    token = env.NOTCH_TOKEN || crypto.randomBytes(24).toString('hex');
    if (mode === 'collector') {
      shared = o.bind || (env.NOTCH_BIND || '').split(',').find(x => x && x !== '127.0.0.1') || tailscaleIp();
      if (!shared) die('Tailscale not found. Use --bind to give this machine\'s IP on your private network.');
    }
    mergeEnv(envFile, { NOTCH_TOKEN: token, NOTCH_PORT: port,
      NOTCH_BIND: !shared ? '127.0.0.1' : shared === '0.0.0.0' ? shared : [...new Set(['127.0.0.1', shared])].join(','),
      ...(!env.NOTCH_CLAUDE_BIN && claudeBin() && { NOTCH_CLAUDE_BIN: claudeBin() }) });
    url = `http://127.0.0.1:${port}`;
    if (shared) shared = `http://${shared}:${port}`;
  }

  // Own copy: deleting or moving the clone doesn't take the services down.
  for (const d of ['collector', 'integrations']) fs.cpSync(path.join(__dirname, d), path.join(SHARE, d), { recursive: true });

  if (mode !== 'join') {
    startService('collector', path.join(SHARE, 'collector', 'collector.js'), start);
    if (start) await waitFor(url, token);
    say(`Collector ${start ? 'running' : 'configured'} at ${shared || url}`);
  }
  say(`Claude Code hooks in ${hooks.apply({ source, url, token, follow })}`);
  if (extras.includes('codeden')) {
    mergeEnv(path.join(CONF, 'codeden.env'), { NOTCH_URL: url, NOTCH_TOKEN: token, NOTCH_SOURCE: source });
    startService('codeden', path.join(SHARE, 'integrations', 'codeden', 'send.js'), start);
    say('CodeDen integration enabled');
  } else stopService('codeden', start);
  if (app) {
    // The app's settings also turn these two on and off: without --with, what is in the file stays.
    writeJson(appFile, { ...appConf, url, token,
      ...(asked.includes('claude-chats') && { chats: true }), ...(asked.includes('dot') && { dotStatus: true }) });
    if (start) {
      say(PACKAGED ? 'Installing the notch app…' : 'Building the notch app (the first time takes about a minute)…');
      const r = spawnSync('/bin/zsh', [path.join(__dirname, 'app', 'install.sh')], { stdio: 'inherit' });
      if (r.status !== 0) die('the app was not installed; see the message above. Collector and hooks are ready: fix it and run this again.');
    }
  }
  writeJson(stateFile, { mode, name, follow, extras, noApp: MAC && !app, ...(mode === 'join' && { url, token }) });

  console.log('\nDone. New Claude Code sessions now show up in the notch.');
  const joinArgs = `--join ${shared} ${token}`;
  if (shared) console.log(`\nOn your other machines, run:\n  ${PACKAGED ? `npx ${PACKAGE_URL} ${joinArgs}` : `./install.sh ${joinArgs}\n  (Windows) .\\install.ps1 ${joinArgs}`}\n\nThe token gives control over your sessions: treat it like a password.`);
}
function claudeBin() {
  const r = run('/bin/sh', '-lc', 'command -v claude');
  return (r.stdout || '').trim().split('\n').pop().match(/^\/.*/)?.[0];
}

main().catch(e => die(e.message));
