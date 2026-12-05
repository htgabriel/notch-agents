# Contributing

Issues and pull requests are welcome, in English please. The project has no dependencies, in Node or in Swift; please keep it that way.

## Running it

```bash
node --test                                                         # collector, hooks and installer, in temporary folders
app/test.sh                                                         # the app's rules
NOTCH_TOKEN=dev NOTCH_DATA=/tmp/notch node collector/collector.js   # test collector
test/simulate.sh sessions                                           # fake sessions in the test collector
```

To see them in a development build of the app, create a `config.json` with the URL and the token `dev`, then run `NOTCH_CONFIG=/path/to/config.json swift run --package-path app`.

## How the code is organized

```
app/                        notch app (Swift, no dependencies)
  Sources/NotchAgents/
    App.swift, Store.swift  the window over the notch, and the state behind it
    Models/                 sessions and configuration
    Services/               where sessions come from and how they are opened or ended
    Views/                  the panel
  build.sh, install.sh      builds the app bundle; installs it
  tests/                    standalone test programs, run by app/test.sh
collector/                  collector (Node, no dependencies)
hooks/                      merges the hooks into Claude Code's settings.json
integrations/               send titles and states from other programs to the collector
test/                       collector and installer tests, and the session simulator
setup.js                    installer, run by npx; in a clone, install.sh and install.ps1 call it
```

## Sending titles from another program

Another program can name the sessions: `POST /titles` with `{"source": "machine-name", "records": [{"id": "<session_id>", "title": "…", "status": "idle", "app": "My app"}]}`. `app` is optional and shows next to the machine name. See [integrations/codeden/send.js](integrations/codeden/send.js).

## Releasing

1. Change `version` in `package.json` and add a section to `CHANGELOG.md`. A test checks that they agree.
2. Merge it, then tag that commit: `git tag v1.2.3 && git push origin v1.2.3`.
3. The [release workflow](.github/workflows/release.yml) runs the tests, builds the package with the app inside and publishes it on GitHub. Send that same file to npm, so both carry identical bytes:

   ```bash
   gh release download v1.2.3 && shasum -a 256 -c notch-agents.tgz.sha256 && npm publish notch-agents.tgz
   ```

To build the package on your Mac, run `npm pack` (it needs the full Xcode).
