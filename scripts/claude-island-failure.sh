#!/bin/zsh
set -euo pipefail
APP_BIN="$HOME/.local/bin/claude-island"
[[ -x "$APP_BIN" ]] && "$APP_BIN" --dismiss-active >/dev/null 2>&1 || true
INPUT="$(cat || true)"

PARSED=$(printf '%s' "$INPUT" | /usr/bin/python3 -c '
import json, os, sys
try:
    d=json.load(sys.stdin)
    text=str(d.get("error") or d.get("error_message") or d.get("message") or "Claude could not finish this turn")
    text = text.replace("\\n", " ").replace("\n", " ").replace("\t", " ")[:220]
    session = str(d.get("session_id") or "")
    cwd = str(d.get("cwd") or "")
    project = os.path.basename(cwd.rstrip("/")) if cwd else ""
    print(text + "\t" + project[:40] + "\t" + session[-8:])
except Exception:
    print("Claude could not finish this turn\t\t")
')
IFS=$'\t' read -r MESSAGE PROJECT SESSION <<< "$PARSED"

if [[ -x "$APP_BIN" ]]; then
  "$APP_BIN" --state error --title "Oops" --message "$MESSAGE" --project "$PROJECT" --session "$SESSION" >/dev/null 2>&1 &
fi
exit 0
