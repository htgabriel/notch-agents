// Merges the notch-agents HTTP hooks into Claude Code's settings.json (or removes them), with a backup first.
const fs = require('fs'), os = require('os'), path = require('path');

const FILE = path.join(os.homedir(), '.claude', 'settings.json');
const QUICK = ['UserPromptSubmit', 'PreToolUse', 'PostToolUse', 'PostToolUseFailure', 'Notification', 'Stop', 'StopFailure', 'SessionEnd'];
const ours = h => h.type === 'http' && /\/hook\?source=/.test(h.url || '');

/** `follow`: only watch. Without it, the PermissionRequest hook stays open until you decide in the notch. */
function apply({ source, url, token, follow = false, remove = false, file = FILE }) {
  const exists = fs.existsSync(file);
  if (remove && !exists) return file;
  const raw = exists ? fs.readFileSync(file, 'utf8') : '{}';
  const settings = JSON.parse(raw.replace(/^\uFEFF/, '') || '{}');   // invalid JSON throws here, before anything is written
  settings.hooks ||= {};

  const want = remove ? {} : Object.fromEntries(QUICK.map(ev => [ev, 5]));
  if (!remove && !follow) want.PermissionRequest = 600;
  const target = `${String(url).replace(/\/$/, '')}/hook?source=${encodeURIComponent(source)}&host=${encodeURIComponent(os.hostname())}`;

  for (const ev of [...QUICK, 'PermissionRequest']) {
    const groups = (settings.hooks[ev] || []).map(g => ({ ...g, hooks: (g.hooks || []).filter(h => !ours(h)) })).filter(g => g.hooks.length);
    if (want[ev]) groups.push({ hooks: [{ type: 'http', url: target, headers: { Authorization: `Bearer ${token}` }, timeout: want[ev] }] });
    if (groups.length) settings.hooks[ev] = groups; else delete settings.hooks[ev];
  }
  if (!Object.keys(settings.hooks).length) delete settings.hooks;

  fs.mkdirSync(path.dirname(file), { recursive: true });
  if (exists) fs.copyFileSync(file, `${file}.bak-notch-${Date.now()}`);
  fs.writeFileSync(file, JSON.stringify(settings, null, 2) + '\n', { mode: 0o600 });
  return file;
}
module.exports = { apply, FILE };
