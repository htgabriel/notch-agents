# Notch Agents

[![CI](https://github.com/htgabriel/notch-agents/actions/workflows/ci.yml/badge.svg)](https://github.com/htgabriel/notch-agents/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Your coding agents in the Mac's notch. See what every Claude Code session is doing, approve permissions, answer questions and end sessions without switching windows, whether they run on this Mac, on a VPS or on a Windows PC. It also shows Codex and ChatGPT running on the Mac.

<p align="center"><img src="docs/panel.png" width="640" alt="The panel open under the notch: a session asking for permission to run npm install, with Approve and Deny buttons, followed by a session on a VPS, a Codex session and a finished session on a Windows PC"></p>

```
Claude Code (Mac, Linux, Windows) ──HTTP hooks──▶ collector (Node) ──▶ notch app (Mac)
                                  ◀── approve, deny, reply, stop ──────┘
```

**Contents:** [Requirements](#requirements) · [Installation](#installation) · [Accounts and services](#accounts-and-services) · [What you can do](#what-you-can-do) · [Configuration](#configuration) · [Security](#security) · [Troubleshooting](#troubleshooting) · [Development](#development)

## Requirements

- **To see the notch:** a Mac with macOS 14 or newer. Without a physical notch, a pill appears at the top of the screen.
- **On every machine:** [Node.js](https://nodejs.org) 20.6 or newer and [Claude Code](https://code.claude.com).
- **On the Mac running the app:** Apple's Command Line Tools (`xcode-select --install`). The app is built on your machine because it isn't signed with a developer account.

Linux and Windows have no screen of their own: their sessions show up in the Mac's notch.

## Installation

On any machine, start with:

```bash
git clone https://github.com/htgabriel/notch-agents.git
cd notch-agents
```

### A single Mac

```bash
./install.sh
```

This installs the collector (listening on this Mac only), the Claude Code hooks and the app, which opens at login. There is nothing else to configure.

### Several machines

One machine that stays on, Mac or Linux, hosts the collector. The others connect to it. Use a private network between them; [Tailscale](https://tailscale.com) is the easiest way, and the installer finds its IP by itself.

**1. On the collector's machine** (a VPS, for example):

```bash
./install.sh --collector
```

Without Tailscale, give the private network IP: `--bind 10.0.0.5`. At the end, the installer prints the exact command, with address and token, to run on the other machines.

**2. On the Mac with the notch and on any other Mac or Linux machine:**

```bash
./install.sh --join http://COLLECTOR-IP:8787 TOKEN
```

On a Mac that only sends sessions, without the notch, add `--no-app`.

**3. On Windows** (PowerShell):

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 --join http://COLLECTOR-IP:8787 TOKEN
```

WSL counts as another machine: run `install.sh` inside it, with a different `--name`.

### Options

| Option | What it does |
|---|---|
| `--name NAME` | the machine's name in the notch (default: the computer's name) |
| `--follow` | only watch; permission requests don't go through the notch. Good for autonomous agents |
| `--port N` | collector port (default: 8787) |
| `--with LIST` | enables extras: `codeden`, `claude-chats`, `dot` (see below) |
| `--local` | takes a Mac back to single-machine mode |
| `--uninstall` | removes hooks, services and app |

**To update:** `git pull` and run the installer again, without options. It repeats your last choices.

The installer merges its hooks into your `~/.claude/settings.json` without touching the ones already there, and backs the file up first.

## Accounts and services

| Service | How to connect | Default |
|---|---|---|
| Claude Code | nothing to do; uses whatever account Claude Code is signed in to on that machine | on |
| Codex and ChatGPT on the Mac | nothing to do; reads the files the ChatGPT app and Codex write on the Mac, with no network access | on |
| claude.ai conversations | "Sign in" in the panel's settings | off, **experimental** |
| Dot's status and ChatGPT conversations on the web or phone | "Sign in" in the panel's settings | off, **experimental** |
| [CodeDen](https://github.com/htgabriel/codeden) | `--with codeden` on the machine where it runs (Node 22.13 or newer) | off |

> [!WARNING]
> The experimental services use the internal APIs of claude.ai and chatgpt.com, which are undocumented. They may stop working without notice and may go against those services' terms of use. Enable them only if you accept that risk. You sign in to your account in a window of the app itself; the session is stored only on your Mac and never goes through the collector.

One claude.ai account and one ChatGPT account at a time. Claude Code sessions can belong to different accounts, one per machine.

## What you can do

| Action | How it works |
|---|---|
| Approve or deny | the permission request waits for your decision in the notch. With no answer in about 10 minutes, or with the app closed, Claude Code's regular dialog appears |
| Answer questions | the options appear in the panel and your choice goes back to Claude |
| Send a message | delivered when the current turn ends. A stopped session on the collector's machine is resumed right away |
| End a session | asks for confirmation and ends the process. On another machine, it uses ssh |
| Open | takes you to the conversation in the Claude app or in the terminal. For another machine, it opens a terminal over ssh |

Codex, ChatGPT, Dot and claude.ai conversations can only be followed and opened.

At the bottom of the panel, the gear opens the settings, the bell mutes alerts and the power button turns the notch off.

The settings list what is connected and let you change it on the spot:

- **Machines:** "Remove" takes a machine out of this notch and sends its permission requests back to its own screen; "Add back" undoes it. The machine keeps sending to the collector, because all of them share one token. To disconnect it for good, run the installer there with `--uninstall`.
- **Accounts:** sign in to claude.ai or ChatGPT, or disconnect, which also erases that sign-in from the app.

**Ending and opening sessions on other machines** takes key-based ssh access and Python 3 on the other machine. Tell the app each machine's host in `~/.config/notch-agents/config.json` and reopen the app:

```json
{
  "sshHost": "user@collector-machine",
  "sshHosts": { "my-pc": "user@my-pc" }
}
```

Add these keys to the ones already in the file. The name in `sshHosts` is the machine's `--name`.

## Configuration

The installer creates everything in `~/.config/notch-agents/`:

| File | What it is | Template |
|---|---|---|
| `collector.env` | the collector's environment variables | [.env.example](.env.example) |
| `config.json` | app preferences | [config.example.json](config.example.json) |
| `codeden.env` | address and token for the CodeDen integration | |

After changing any of them, run the installer again to restart the services.

In `config.json`, `previousAfterMinutes` sets how many minutes a stopped session takes to move down to "Earlier", and `"openai": false` turns Codex and ChatGPT off.

## Security

- The token allows approving commands and sending messages to your sessions. Treat it like a password. It is stored in plain text in `~/.claude/settings.json` and `~/.config/notch-agents/`; the files the installer creates are readable only by your user.
- The collector speaks unencrypted HTTP. Don't expose it to the internet: use Tailscale, WireGuard or another private network.
- The collector receives excerpts of prompts, commands and replies, and stores them in `~/.notch-agents/`. Nothing leaves your machines.

## Troubleshooting

- **"Can't reach the collector":** try `curl http://IP:8787/health`. The log is in `~/Library/Logs/notch-agents-collector.log` on a Mac and in `journalctl --user -u notch-agents-collector` on Linux.
- **A session doesn't show up:** it appears at the first prompt or command after the installation. If it was already open, restart it.
- **The service stopped after a Node update:** run the installer again; it records the path of the Node in use.
- **The service stops when you log out of the VPS:** `sudo loginctl enable-linger $USER`.

Cloud sessions (claude.ai/code) don't show up yet.

## Development

```bash
node --test                                                         # collector, hooks and installer, in temporary folders
app/test.sh                                                         # the app's rules
NOTCH_TOKEN=dev NOTCH_DATA=/tmp/notch node collector/collector.js   # test collector
test/simulate.sh sessions                                           # fake sessions in the test collector
```

To see them in a development build of the app, create a `config.json` with the URL and the token `dev`, then run `NOTCH_CONFIG=/path/to/config.json swift run --package-path app`.

```
app/                        notch app (Swift, no dependencies)
  Sources/NotchAgents/
    App.swift, Store.swift  the window over the notch, and the state behind it
    Models/                 sessions and configuration
    Services/               where sessions come from and how they are opened or ended
    Views/                  the panel
  tests/                    standalone test programs, run by app/test.sh
collector/                  collector (Node, no dependencies)
hooks/                      merges the hooks into Claude Code's settings.json
integrations/               send titles and states from other programs to the collector
test/                       collector and installer tests, and the session simulator
setup.js                    installer; install.sh and install.ps1 only check Node and call it
```

Another program can name the sessions: `POST /titles` with `{"source": "machine-name", "records": [{"id": "<session_id>", "title": "…", "status": "idle", "app": "My app"}]}`. `app` is optional and shows next to the machine name. See [integrations/codeden/send.js](integrations/codeden/send.js).

Issues and pull requests are welcome, in English please.

## License

[MIT](LICENSE). An independent project, not affiliated with Anthropic or OpenAI. Claude, ChatGPT and Codex are trademarks of their respective owners.
