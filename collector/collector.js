#!/usr/bin/env node
// The notch-agents collector: receives Claude Code hooks, keeps the state of every session,
// streams it over SSE to the notch app and returns your decisions (approve, deny, stop, reply).
// No dependencies. Configured through environment variables: see .env.example.
const http = require('http');
const fs = require('fs');
const path = require('path');
const os = require('os');
const crypto = require('crypto');
const { spawn } = require('child_process');

const PORT = Number(process.env.NOTCH_PORT || 8787);
const BINDS = (process.env.NOTCH_BIND || '127.0.0.1').split(',').map(s => s.trim()).filter(Boolean);
const TOKEN = process.env.NOTCH_TOKEN || '';
const DATA = process.env.NOTCH_DATA || path.join(os.homedir(), '.notch-agents');
const STATE_FILE = path.join(DATA, 'state.json');
const HOLD_MS = Number(process.env.NOTCH_HOLD_MS || 580000);
const CLAUDE_BIN = process.env.NOTCH_CLAUDE_BIN || 'claude';
const RESUME_ARGS = (process.env.NOTCH_RESUME_ARGS || '').split(' ').filter(Boolean);
const DAY = 24 * 3600e3;
const STATUS_TTL = 5 * 60e3;   // a state sent by an integration is good for 5 min without fresh news

if (!TOKEN) { console.error('Set NOTCH_TOKEN.'); process.exit(1); }
fs.mkdirSync(DATA, { recursive: true, mode: 0o700 });

/** @type {Map<string, any>} */
const sessions = new Map();
const waiters = new Map();   // pending request id -> { resolve, timer, sessionId }
const clients = new Set();   // open SSE responses
const titles = new Map();    // source -> { at, byId, byFolder }, sent by integrations

try {
  for (const s of JSON.parse(fs.readFileSync(STATE_FILE, 'utf8'))) {
    s.pending = null;
    if (s.status === 'waiting') s.status = 'idle';
    s.wasActive = isActive(s);
    sessions.set(s.id, s);
  }
} catch {}

function isActive(s) { return s.status === 'running' || s.status === 'waiting'; }
const clip = (v, n) => (typeof v === 'string' ? v.replace(/\s+/g, ' ').trim().slice(0, n) : null);

// What goes to the app and to disk, without the internal fields.
const strip = ({ stopRequested, queuedReply, wasActive, ...pub }) => pub;
function snapshot() {
  return [...sessions.values()].sort((a, b) => b.updatedAt - a.updatedAt).map(s => withTitle(strip(s)));
}

let saveTimer = null;
function publish() {
  const now = Date.now();
  for (const [id, s] of sessions) {
    if (['done', 'error'].includes(s.status) && now - s.updatedAt > DAY) { sessions.delete(id); continue; }
    // Turn: starts when the session begins working and ends when it stops.
    const active = isActive(s);
    if (active !== s.wasActive) {
      if (active) s.turnStartedAt = now; else s.idleSince = now;
      s.wasActive = active;
    }
  }
  const msg = `data: ${JSON.stringify({ sessions: snapshot() })}\n\n`;
  for (const c of clients) c.write(msg);
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => fs.writeFile(STATE_FILE, JSON.stringify([...sessions.values()].map(strip)), { mode: 0o600 }, () => {}), 500);
}

// Titles and states from integrations (e.g. CodeDen). Some programs end Claude Code without firing the Stop
// hook, and the session would look "working" forever; whoever manages it knows its real state.
function handleTitles(body) {
  const source = clip(body.source, 64);
  if (!source || !Array.isArray(body.records)) return false;
  const byId = new Map(), byFolder = [];
  for (const r of body.records.slice(0, 5000)) {
    const rec = { id: r.id || null, title: clip(r.title, 200), status: r.status || null, app: clip(r.app, 40) };
    if (!rec.title) continue;
    if (rec.id && (!byId.has(rec.id) || rec.status)) byId.set(rec.id, rec);
    if (r.folder) byFolder.push([String(r.folder).toLowerCase(), rec]);
  }
  byFolder.sort((a, b) => b[0].length - a[0].length);   // most specific folder first
  titles.set(source, { at: Date.now(), byId, byFolder });
  return true;
}
function withTitle(s) {
  const t = titles.get(s.source);
  if (!t) return s;
  const cwd = (s.cwd || '').toLowerCase();
  const own = t.byId.get(s.id);
  const rec = own || t.byFolder.find(([f]) => cwd === f || cwd.startsWith(f + '/') || cwd.startsWith(f + '\\'))?.[1];
  if (!rec) return s;
  const out = { ...s, label: s.label || rec.title, ...(rec.app && { app: rec.app }) };
  if (!isActive(s) || !rec.status || Date.now() - t.at > STATUS_TTL) return out;
  if (!own && rec.id && rec.id !== s.id) out.status = 'done';   // the conversation already moved on to another session
  else if (['stopped', 'completed'].includes(rec.status)) out.status = 'done';
  else if (rec.status === 'idle' && s.status !== 'waiting') out.status = 'idle';
  return out;
}

function toolSummary(name, input = {}) {
  if (name === 'Bash') return clip(input.command, 240);
  if (input.file_path) return String(input.file_path);
  if (input.url) return String(input.url);
  if (input.pattern) return String(input.pattern);
  if (input.description) return clip(input.description, 240);
  return clip(JSON.stringify(input), 160);
}

/** Holds the hook until someone decides in the notch, Claude Code gives up (res closes) or time runs out. */
function hold(s, res, pending) {
  if (s.pending) settle(s.pending.id, { behavior: 'gone' });   // only one at a time in the notch; the previous one falls back to the regular dialog
  const id = crypto.randomUUID();
  s.pending = { id, ...pending };
  s.status = 'waiting';
  res.on('close', () => settle(id, { behavior: 'gone' }));
  return new Promise(resolve => {
    waiters.set(id, { resolve, sessionId: s.id, timer: setTimeout(() => settle(id, { behavior: 'timeout' }), HOLD_MS) });
    publish();
  });
}
function settle(id, decision) {
  const w = waiters.get(id);
  if (!w) return false;
  clearTimeout(w.timer);
  waiters.delete(id);
  const s = sessions.get(w.sessionId);
  if (s?.pending?.id === id) { s.pending = null; s.status = 'running'; s.updatedAt = Date.now(); }
  w.resolve(decision);
  publish();
  return true;
}

async function handleHook(body, q, res) {
  const id = body.session_id;
  if (!id) return {};
  const ev = body.hook_event_name;
  const now = Date.now();
  let s = sessions.get(id);
  if (!s) {
    s = { id, source: q.get('source') || 'vps', host: q.get('host') || os.hostname(),
          startedAt: now, turnStartedAt: now, status: 'running', pending: null, wasActive: true };
    sessions.set(id, s);
  }
  s.updatedAt = now;
  // The name comes from the folder the session started in; `cd` into subfolders doesn't change the title.
  if (body.cwd) { s.cwd = body.cwd; s.project ||= body.cwd.split(/[\\/]/).filter(Boolean).pop() || body.cwd; }
  if (body.transcript_path) s.transcriptPath = body.transcript_path;

  if (s.stopRequested && ['PreToolUse', 'PostToolUse', 'UserPromptSubmit'].includes(ev)) {
    s.stopRequested = false; s.status = 'idle'; s.lastMessage = 'Stopped from the notch.';
    publish();
    return { continue: false, stopReason: 'Stopped from the notch.' };
  }

  switch (ev) {
    case 'UserPromptSubmit':
      s.status = 'running'; s.lastPrompt = clip(body.prompt, 240); break;

    case 'PreToolUse':
      s.status = s.pending ? 'waiting' : 'running';
      s.lastTool = { name: body.tool_name, summary: toolSummary(body.tool_name, body.tool_input) }; break;

    case 'PermissionRequest': {
      const summary = toolSummary(body.tool_name, body.tool_input);
      s.lastTool = { name: body.tool_name, summary };
      // No notch app connected: don't hold it, go straight to the regular dialog.
      if (clients.size === 0) { s.status = 'waiting'; break; }
      // Question with options (AskUserQuestion): send the options instead of approve/deny.
      const questions = body.tool_name === 'AskUserQuestion' && Array.isArray(body.tool_input?.questions)
        ? body.tool_input.questions.map(x => ({
            question: String(x.question || ''), header: x.header || null, multiSelect: !!x.multiSelect,
            options: (x.options || []).map(o => ({ label: String(o.label || ''), description: o.description || null })),
          })) : null;
      const d = await hold(s, res, { kind: 'permission', tool: body.tool_name,
        summary: questions ? clip(questions[0]?.question, 240) : summary, ...(questions && { questions }) });
      if (d.behavior !== 'allow' && d.behavior !== 'deny') return {};   // falls back to the regular dialog
      const decision = { behavior: d.behavior };
      if (d.behavior === 'allow' && questions && d.answers) decision.updatedInput = { ...body.tool_input, answers: d.answers };
      if (d.behavior === 'deny') decision.message = d.message || 'Denied from the notch.';
      return { hookSpecificOutput: { hookEventName: 'PermissionRequest', decision } };
    }

    case 'PostToolUse': case 'PostToolUseFailure':
      if (!s.pending) s.status = 'running'; break;

    case 'Notification':
      s.lastMessage = clip(body.message, 300) || s.lastMessage;
      if (body.notification_type === 'idle_prompt') s.status = 'idle';
      else if (body.notification_type === 'permission_prompt' && !s.pending) s.status = 'waiting';
      break;

    case 'Stop':
      s.lastMessage = clip(body.last_assistant_message, 400) || s.lastMessage;
      if (s.queuedReply && !body.stop_hook_active) {
        const reason = s.queuedReply; s.queuedReply = null;
        s.lastPrompt = clip(reason, 240); s.status = 'running';
        publish();
        return { decision: 'block', reason };
      }
      s.status = 'idle'; break;

    case 'StopFailure':
      s.status = 'error'; s.lastMessage = clip(body.error || body.message, 300) || 'API failure.'; break;

    case 'SessionEnd':
      if (s.pending) settle(s.pending.id, { behavior: 'gone' });
      s.status = s.status === 'error' ? 'error' : 'done'; break;
  }
  publish();
  return {};
}

/** Resumes a stopped session on this machine. NOTCH_RESUME_ARGS adds options to `claude` (e.g. a permission mode). */
function resume(s, text) {
  const log = fs.openSync(path.join(DATA, `resume-${path.basename(s.id)}.log`), 'a', 0o600);
  const child = spawn(CLAUDE_BIN, ['-p', '--resume', s.id, ...RESUME_ARGS, '--', text],
    { cwd: s.cwd || os.homedir(), detached: true, stdio: ['ignore', log, log] });
  fs.closeSync(log);
  child.on('error', e => { s.status = 'error'; s.lastMessage = `Failed to resume: ${e.message}`; publish(); });
  child.unref();
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = []; let size = 0;
    req.on('data', c => { chunks.push(c); size += c.length; if (size > 5e6) req.destroy(new Error('body too large')); });
    req.on('end', () => { try { resolve(size ? JSON.parse(Buffer.concat(chunks).toString('utf8')) : {}); } catch (e) { reject(e); } });
    req.on('error', reject);
  });
}
function authed(req) {
  const a = Buffer.from((req.headers.authorization || '').replace(/^Bearer\s+/i, '')), b = Buffer.from(TOKEN);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
const json = (res, code, obj) => { res.writeHead(code, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(obj)); };

async function onRequest(req, res) {
  const url = new URL(req.url, 'http://x');
  const route = `${req.method} ${url.pathname}`;
  if (route === 'GET /health') return json(res, 200, { ok: true });
  if (!authed(req)) return json(res, 401, { error: 'unauthorized' });
  try {
    if (route === 'POST /hook') return json(res, 200, await handleHook(await readBody(req), url.searchParams, res));
    if (route === 'POST /titles') {
      if (!handleTitles(await readBody(req))) return json(res, 400, { error: 'source and records are required' });
      publish();
      return json(res, 200, { ok: true });
    }
    if (route === 'GET /sessions') return json(res, 200, { sessions: snapshot() });
    if (route === 'GET /events') {
      res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache', Connection: 'keep-alive' });
      res.write(`data: ${JSON.stringify({ sessions: snapshot() })}\n\n`);
      clients.add(res);
      res.on('close', () => clients.delete(res));
      return;
    }

    const [root, id, action] = url.pathname.split('/').filter(Boolean);
    const s = root === 'sessions' && sessions.get(id);
    if (!s) return json(res, 404, { error: 'not found' });
    if (req.method === 'DELETE' && !action) {
      if (s.pending) settle(s.pending.id, { behavior: 'gone' });
      sessions.delete(s.id); publish();
      return json(res, 200, { ok: true });
    }
    if (req.method !== 'POST') return json(res, 405, { error: 'method' });
    const body = await readBody(req);
    if (action === 'decision') {
      if (!['allow', 'deny'].includes(body.behavior)) return json(res, 400, { error: 'behavior' });
      const answers = body.answers && typeof body.answers === 'object' ? body.answers : undefined;
      const ok = !!s.pending && settle(s.pending.id, { behavior: body.behavior, message: body.message, answers });
      return json(res, ok ? 200 : 409, { ok });
    }
    if (action === 'stop') {
      s.stopRequested = true;
      if (s.pending) settle(s.pending.id, { behavior: 'deny', message: 'Stopped from the notch.' });
      publish();
      return json(res, 200, { ok: true, mode: 'next-tool-call' });
    }
    if (action === 'reply') {
      const text = String(body.text || '').trim();
      if (!text) return json(res, 400, { error: 'text' });
      // "vps" is the collector's own machine: the only one where a stopped session can be resumed.
      if (s.source === 'vps' && !isActive(s)) {
        s.status = 'running'; s.lastPrompt = clip(text, 240); s.updatedAt = Date.now();
        resume(s, text); publish();
        return json(res, 200, { ok: true, mode: 'resumed' });
      }
      s.queuedReply = text;
      return json(res, 200, { ok: true, mode: 'queued' });
    }
    json(res, 404, { error: 'not found' });
  } catch (e) {
    if (!res.headersSent) json(res, 400, { error: String(e.message || e) });
  }
}

setInterval(() => { for (const c of clients) c.write(': ping\n\n'); }, 20000);
for (const host of BINDS) {
  const srv = http.createServer(onRequest);
  srv.requestTimeout = 0; srv.headersTimeout = 0; srv.keepAliveTimeout = 0; srv.timeout = 0;   // hooks and SSE stay open
  srv.listen(PORT, host, () => console.log(`notch-agents: collector at http://${host}:${srv.address().port}`));
}
