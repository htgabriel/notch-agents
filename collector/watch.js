#!/usr/bin/env node
// Follows a Claude Code session's transcript (.jsonl) live, read-only.
// Usage: node watch.js <transcript.jsonl> [past entries to show = 30]
// Never touches the session: it only reads the file and follows what gets written. Ctrl+C quits.
const fs = require('fs');
const file = process.argv[2];
const backlog = Number(process.argv[3] || 30);
if (!file) { console.error('Usage: watch.js <transcript.jsonl>'); process.exit(1); }

const c = { dim: '\x1b[2m', cyan: '\x1b[36m', yellow: '\x1b[33m', green: '\x1b[32m', red: '\x1b[31m', bold: '\x1b[1m', off: '\x1b[0m' };
const clip = (s, lines, chars) => {
  let out = String(s ?? '').replace(/\r/g, '').trimEnd();
  const all = out.split('\n');
  if (all.length > lines) out = all.slice(0, lines).join('\n') + `\n… (+${all.length - lines} lines)`;
  return out.length > chars ? out.slice(0, chars) + ' …' : out;
};
const indent = (s, pad = '    ') => s.split('\n').map(l => pad + l).join('\n');
const time = ts => { const d = ts ? new Date(ts) : new Date(); return isNaN(d) ? '' : d.toTimeString().slice(0, 8); };

function toolLine(name, input = {}) {
  if (name === 'Bash') return clip(input.command, 6, 600);
  if (input.file_path) return String(input.file_path);
  if (input.pattern) return String(input.pattern) + (input.path ? `  in ${input.path}` : '');
  if (input.url) return String(input.url);
  if (input.description) return clip(input.description, 2, 200);
  if (input.prompt) return clip(input.prompt, 2, 200);
  return clip(JSON.stringify(input), 2, 200);
}
function resultText(content) {
  if (typeof content === 'string') return content;
  if (Array.isArray(content)) return content.map(x => (x.type === 'text' ? x.text : `[${x.type}]`)).join('\n');
  return '';
}

function render(j) {
  if (j.type !== 'user' && j.type !== 'assistant') return null;
  const content = j.message?.content;
  const side = j.isSidechain ? `${c.dim}[subagent]${c.off} ` : '';
  const t = `${c.dim}${time(j.timestamp)}${c.off} `;
  const out = [];
  if (typeof content === 'string') {
    if (j.type === 'user') out.push(`${t}${side}${c.yellow}› ${clip(content, 8, 700)}${c.off}`);
    else out.push(`${t}${side}${content}`);
  } else if (Array.isArray(content)) {
    for (const x of content) {
      if (x.type === 'text' && x.text?.trim()) {
        out.push(j.type === 'user' ? `${t}${side}${c.yellow}› ${clip(x.text, 8, 700)}${c.off}` : `${t}${side}${c.bold}${x.text.trim()}${c.off}`);
      } else if (x.type === 'tool_use') {
        out.push(`${t}${side}${c.cyan}▶ ${x.name}${c.off}  ${toolLine(x.name, x.input)}`);
      } else if (x.type === 'tool_result') {
        const txt = clip(resultText(x.content), 8, 800);
        if (txt) out.push(indent(`${x.is_error ? c.red : c.dim}${txt}${c.off}`));
      }
      // "thinking" is left out: it is long and doesn't say what the agent did.
    }
  }
  return out.length ? out.join('\n') : null;
}

function parse(chunk) {
  const lines = [];
  for (const l of chunk.split('\n')) {
    if (!l.trim()) continue;
    try { const r = render(JSON.parse(l)); if (r) lines.push(r); } catch {}
  }
  return lines;
}

let pos = 0, rest = '';
function readNew(limit) {
  let size;
  try { size = fs.statSync(file).size; } catch { return; }
  if (size < pos) { pos = 0; rest = ''; }
  if (size === pos) return;
  const fd = fs.openSync(file, 'r');
  const buf = Buffer.alloc(size - pos);
  fs.readSync(fd, buf, 0, buf.length, pos);
  fs.closeSync(fd);
  pos = size;
  const text = rest + buf.toString('utf8');
  const cut = text.lastIndexOf('\n');
  rest = cut < 0 ? text : text.slice(cut + 1);
  if (cut < 0) return;
  let lines = parse(text.slice(0, cut));
  if (limit && lines.length > limit) {
    console.log(`${c.dim}… ${lines.length - limit} earlier entries omitted${c.off}`);
    lines = lines.slice(-limit);
  }
  if (lines.length) console.log(lines.join('\n'));
}

console.log(`${c.green}${c.bold}Following (read-only)${c.off} ${c.dim}${file}\nCtrl+C to quit.${c.off}\n`);
if (!fs.existsSync(file)) console.log(`${c.dim}No transcript yet; waiting…${c.off}`);
readNew(backlog);
setInterval(() => readNew(0), 700);
