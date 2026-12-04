#!/usr/bin/env node
// Sends the collector the title and state of this machine's CodeDen conversations (and the titles from the Claude app's Code tab).
// Read-only: opens ~/.codeden/codeden.db in readonly mode. Needs Node 22.13+ (node:sqlite).
// Usage: node send.js [--once]. Reads NOTCH_URL, NOTCH_TOKEN and NOTCH_SOURCE from the environment.
const fs = require('fs'), os = require('os'), path = require('path');

const { NOTCH_URL, NOTCH_TOKEN, NOTCH_SOURCE } = process.env;
const DB = process.env.CODEDEN_DB || path.join(os.homedir(), '.codeden', 'codeden.db');
const CLAUDE = process.env.CLAUDE_DESKTOP_SESSIONS || path.join(
  process.platform === 'win32' ? process.env.APPDATA || '' : process.platform === 'darwin'
    ? path.join(os.homedir(), 'Library', 'Application Support') : path.join(os.homedir(), '.config'),
  'Claude', 'claude-code-sessions');

function codeden() {
  if (!fs.existsSync(DB)) return [];
  const { DatabaseSync } = require('node:sqlite');
  const db = new DatabaseSync(DB, { readOnly: true });
  try {
    return db.prepare(`select resume_token, title, purpose, status, worktree_path, cwd from sessions
                       where updated_at > strftime('%Y-%m-%dT%H:%M:%S', 'now', '-30 days')`).all()
      .map(r => ({ id: r.resume_token, title: (r.title || r.purpose || '').trim(), status: r.status, folder: r.worktree_path || r.cwd, app: 'CodeDen' }))
      .filter(r => r.title);
  } finally { db.close(); }
}

const cache = new Map();   // file -> { mtime, rec }: only re-reads what changed
function claudeDesktop() {
  let files = [];
  try { files = fs.readdirSync(CLAUDE, { recursive: true }).filter(f => /(^|[\\/])local_[^\\/]*\.json$/.test(f)); } catch { return []; }
  return files.map(f => {
    const file = path.join(CLAUDE, f);
    try {
      const mtime = fs.statSync(file).mtimeMs;
      if (cache.get(file)?.mtime !== mtime) {
        const o = JSON.parse(fs.readFileSync(file, 'utf8'));
        cache.set(file, { mtime, rec: o.cliSessionId && o.title ? { id: o.cliSessionId, title: o.title } : null });
      }
      return cache.get(file).rec;
    } catch { return null; }
  }).filter(Boolean);
}

async function send() {
  const records = [...codeden(), ...claudeDesktop()];
  const r = await fetch(`${NOTCH_URL.replace(/\/$/, '')}/titles`, {
    method: 'POST', signal: AbortSignal.timeout(10000),
    headers: { Authorization: `Bearer ${NOTCH_TOKEN}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ source: NOTCH_SOURCE, records }),
  });
  if (!r.ok) throw new Error(`the collector answered ${r.status}`);
  return records.length;
}

if (!NOTCH_URL || !NOTCH_TOKEN || !NOTCH_SOURCE) { console.error('Set NOTCH_URL, NOTCH_TOKEN and NOTCH_SOURCE.'); process.exit(1); }
if (process.argv.includes('--once')) {
  send().then(n => console.log(`${n} conversations sent`), e => { console.error(e.message); process.exitCode = 1; });
} else {
  let failing = false;
  (async function loop() {
    try { await send(); if (failing) console.log('sending again'); failing = false; }
    catch (e) { if (!failing) console.error(`failed: ${e.message}`); failing = true; }
    setTimeout(loop, 20000);
  })();
}
