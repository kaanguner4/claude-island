#!/bin/zsh
set -euo pipefail

APP_BIN="$HOME/.local/bin/claude-island"
INPUT="$(cat || true)"
PAYLOAD_FILE="$(mktemp -t claude-island-question-payload.XXXXXX)"
DECISION_FILE="$(mktemp -t claude-island-question-answer.XXXXXX)"
rm -f "$DECISION_FILE"
trap 'rm -f "$PAYLOAD_FILE" "$DECISION_FILE"' EXIT

# Keep only the AskUserQuestion payload the UI needs.
printf '%s' "$INPUT" | /usr/bin/python3 -c '
import json, sys
try:
    data=json.load(sys.stdin)
    ti=data.get("tool_input") or {}
    questions=ti.get("questions") or []
    print(json.dumps({"questions": questions}, ensure_ascii=False))
except Exception:
    print(json.dumps({"questions": []}))
' > "$PAYLOAD_FILE"

# Which session/project this question belongs to, so the Island can label it
# and (via the actual question text) tell this session's card apart from a
# sibling session's card when several are open in the same VS Code window.
PARSED=$(printf '%s' "$INPUT" | /usr/bin/python3 -c '
import json, os, sys
try:
    data = json.load(sys.stdin)
    ti = data.get("tool_input") or {}
    questions = ti.get("questions") or []
    q = ""
    if questions and isinstance(questions[0], dict):
        q = str(questions[0].get("question") or "")
    q = q.replace("\t", " ").replace("\n", " ").strip()
    if not q: q = "Choose an answer"
    session = str(data.get("session_id") or "")
    cwd = str(data.get("cwd") or "")
    project = os.path.basename(cwd.rstrip("/")) if cwd else ""
    print(q[:220] + "\t" + project[:40] + "\t" + session[-8:])
except Exception:
    print("Choose an answer\t\t")
')
IFS=$'\t' read -r QMESSAGE PROJECT SESSION <<< "$PARSED"

if [[ ! -x "$APP_BIN" ]]; then
  printf '%s\n' '{}'
  exit 0
fi

"$APP_BIN" --state question --title "Claude has a question" --message "$QMESSAGE" --project "$PROJECT" --session "$SESSION" --payload-file "$PAYLOAD_FILE" --decision-file "$DECISION_FILE" --parent-pid "$$" >/dev/null 2>&1 &
APP_PID=$!

while kill -0 "$APP_PID" 2>/dev/null; do
  [[ -f "$DECISION_FILE" ]] && break
  sleep 0.10
done
wait "$APP_PID" 2>/dev/null || true

if [[ ! -f "$DECISION_FILE" ]]; then
  printf '%s\n' '{}'
  exit 0
fi

ANSWERS="$(cat "$DECISION_FILE" 2>/dev/null || echo '{}')"

printf '%s' "$INPUT" | ANSWERS_JSON="$ANSWERS" /usr/bin/python3 -c '
import json, os, sys
try:
    data=json.load(sys.stdin)
    ti=data.get("tool_input") or {}
    questions=ti.get("questions") or []
    answers=json.loads(os.environ.get("ANSWERS_JSON", "{}"))
    out={
      "hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "allow",
        "updatedInput": {"questions": questions, "answers": answers}
      }
    }
    print(json.dumps(out, ensure_ascii=False))
except Exception:
    print("{}")
'
