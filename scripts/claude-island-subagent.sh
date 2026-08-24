#!/bin/zsh
set -euo pipefail
APP_BIN="$HOME/.local/bin/claude-island"
[[ -x "$APP_BIN" ]] && "$APP_BIN" --dismiss-active >/dev/null 2>&1 || true
INPUT="$(cat || true)"

PARSED=$(printf '%s' "$INPUT" | /usr/bin/python3 -c '
import json, os, sys
try:
    d=json.load(sys.stdin)
    a=str(d.get("agent_type") or "Background agent")
    a = a.replace("\\n"," ").replace("\n"," ").replace("\t"," ")[:80]
    session = str(d.get("session_id") or "")
    cwd = str(d.get("cwd") or "")
    project = os.path.basename(cwd.rstrip("/")) if cwd else ""
    print(a + "\t" + project[:40] + "\t" + session[-8:])
except Exception:
    print("Background agent\t\t")
')
IFS=$'\t' read -r AGENT PROJECT SESSION <<< "$PARSED"

if [[ -x "$APP_BIN" ]]; then
  "$APP_BIN" --state working --title "Working on it…" --message "$AGENT agent started in the background" --project "$PROJECT" --session "$SESSION" >/dev/null 2>&1 &
fi
exit 0
