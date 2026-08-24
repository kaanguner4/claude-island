#!/bin/zsh
set -euo pipefail

APP_BIN="$HOME/.local/bin/claude-island"
[[ -x "$APP_BIN" ]] && "$APP_BIN" --dismiss-active >/dev/null 2>&1 || true
INPUT="$(cat || true)"

PARSED=$(printf '%s' "$INPUT" | /usr/bin/python3 -c '
import json, os, sys
try:
    data = json.load(sys.stdin)
    kind = str(data.get("notification_type") or "")
    title = str(data.get("title") or "Claude Code")
    msg = str(data.get("message") or "Claude needs your attention")
    clean = lambda s: str(s).replace("\\t", " ").replace("\\n", " ").replace("\t", " ").replace("\n", " ").strip()
    title, msg = clean(title), clean(msg)

    state = "notification"
    if kind == "idle_prompt":
        state, title = "question", "Claude is waiting"
    elif kind == "agent_needs_input":
        state, title = "question", "Background agent needs you"
    elif kind == "agent_completed":
        state, title = "completed", "Background agent finished"

    session = str(data.get("session_id") or "")
    cwd = str(data.get("cwd") or "")
    project = os.path.basename(cwd.rstrip("/")) if cwd else ""

    print(state + "\t" + title[:80] + "\t" + msg[:220] + "\t" + project[:40] + "\t" + session[-8:])
except Exception:
    print("notification\tClaude Code\tClaude needs your attention\t\t")
')

IFS=$'\t' read -r STATE TITLE MESSAGE PROJECT SESSION <<< "$PARSED"

if [[ -x "$APP_BIN" ]]; then
  "$APP_BIN" --state "$STATE" --title "$TITLE" --message "$MESSAGE" --project "$PROJECT" --session "$SESSION" >/dev/null 2>&1 &
fi
