#!/bin/zsh
set -euo pipefail
APP_BIN="$HOME/.local/bin/claude-island"
if [[ -x "$APP_BIN" ]]; then
  "$APP_BIN" --dismiss-active >/dev/null 2>&1 || true
fi
exit 0
