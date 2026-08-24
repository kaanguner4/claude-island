#!/bin/zsh
set -euo pipefail
APP_BIN="$HOME/.local/bin/claude-island"
[[ -x "$APP_BIN" ]] && "$APP_BIN" --dismiss-active >/dev/null 2>&1 || true
INPUT="$(cat || true)"

PARSED=$(printf '%s' "$INPUT" | /usr/bin/python3 -c '
import json, os, re, sys
try:
    data=json.load(sys.stdin)
    bg=data.get("background_tasks") or []
    msg=str(data.get("last_assistant_message") or "").replace("\\n", " ").replace("\n", " ").replace("\t", " ").strip()
    session = str(data.get("session_id") or "")
    cwd = str(data.get("cwd") or "")
    project = os.path.basename(cwd.rstrip("/")) if cwd else ""
    tail = "\t" + project[:40] + "\t" + session[-8:]
    if bg:
        first=bg[0] if isinstance(bg[0], dict) else {}
        desc=str(first.get("description") or first.get("command") or first.get("type") or "background work").replace("\t", " ")
        extra=max(0, len(bg)-1)
        detail=desc + (f" + {extra} more" if extra else "")
        print("waiting\tStill cooking\t" + detail[:220] + tail)
    elif "?" in msg[-220:] or re.search(r"\\b(would you like|do you want|which|should i|can you|could you)\\b", msg.lower()):
        print("question\tClaude is waiting for you\t" + (msg[:220] or "Claude needs your input") + tail)
    else:
        print("completed\tDone!\t" + (msg[:220] or "Claude finished the task") + tail)
except Exception:
    print("completed\tDone!\tClaude finished the task\t\t")
')

IFS=$'\t' read -r STATE TITLE MESSAGE PROJECT SESSION <<< "$PARSED"

if [[ -x "$APP_BIN" ]]; then
  "$APP_BIN" --state "$STATE" --title "$TITLE" --message "$MESSAGE" --project "$PROJECT" --session "$SESSION" >/dev/null 2>&1 &
fi
exit 0
