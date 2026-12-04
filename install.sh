#!/bin/sh
# Installs from a clone, on Mac and Linux. Options: ./install.sh --help
command -v node >/dev/null 2>&1 || { echo "Node.js 20.6 or newer is required: https://nodejs.org" >&2; exit 1; }
exec node "$(dirname "$0")/setup.js" "$@"
