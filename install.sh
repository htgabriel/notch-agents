#!/bin/sh
# Mac and Linux. Options: ./install.sh --help
set -e
cd "$(dirname "$0")"
if ! command -v node >/dev/null 2>&1; then
  echo "Node.js 20.6 or newer is required: https://nodejs.org" >&2; exit 1
fi
if ! node -e 'const [a,b]=process.versions.node.split(".").map(Number);process.exit(a>20||(a===20&&b>=6)?0:1)'; then
  echo "Node $(node -v) is too old; install 20.6 or newer: https://nodejs.org" >&2; exit 1
fi
exec node setup.js "$@"
