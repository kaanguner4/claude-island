#!/bin/zsh
set -euo pipefail

APP_BIN="$HOME/.local/bin/claude-island"
INPUT="$(cat || true)"
DECISION_FILE="$(mktemp -t claude-island-permission.XXXXXX)"
rm -f "$DECISION_FILE"
trap 'rm -f "$DECISION_FILE"' EXIT

PARSED=$(printf '%s' "$INPUT" | /usr/bin/python3 -c '
import json, os, sys

def compact(value):
    if value is None: return ""
    if isinstance(value, str): return value
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))

try:
    data = json.load(sys.stdin)
    tool = str(data.get("tool_name") or "Tool")
    ti = data.get("tool_input") or {}
    if isinstance(ti, dict):
        detail = ti.get("description") or ti.get("command") or ti.get("file_path") or ti.get("url") or ""
        file_path = ti.get("file_path") or ti.get("path") or ""
    else:
        detail = compact(ti)
        file_path = ""
    detail = compact(detail).replace("\\t", " ").replace("\\n", " ").replace("\n", " ").replace("\t", " ").strip()
    if not detail: detail = f"Claude wants to use {tool}"
    session = str(data.get("session_id") or "")
    cwd = str(data.get("cwd") or "")
    project = os.path.basename(cwd.rstrip("/")) if cwd else ""
    file_label = os.path.basename(str(file_path)).replace("\t", " ") if file_path else ""
    fields = [tool.replace("\\t", " ").replace("\t", " ")[:60], detail[:280], project[:40], session[-8:], file_label[:60]]
    print("\t".join(fields))
except Exception:
    print("Tool\tClaude needs permission to continue\t\t\t")
')

IFS=$'\t' read -r TOOL MESSAGE PROJECT SESSION FILE_LABEL <<< "$PARSED"

if [[ ! -x "$APP_BIN" ]]; then
  echo '{}'
  exit 0
fi

"$APP_BIN" --state permission --title "Permission needed" --tool "$TOOL" --message "$MESSAGE" --project "$PROJECT" --session "$SESSION" --file "$FILE_LABEL" --decision-file "$DECISION_FILE" --parent-pid "$$" >/dev/null 2>&1 &
APP_PID=$!

while kill -0 "$APP_PID" 2>/dev/null; do
  [[ -f "$DECISION_FILE" ]] && break
  sleep 0.10
done
wait "$APP_PID" 2>/dev/null || true

DECISION=""
[[ -f "$DECISION_FILE" ]] && DECISION="$(cat "$DECISION_FILE" 2>/dev/null || true)"

case "$DECISION" in
  allow)
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
    ;;
  deny)
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied from Claude Island"}}}'
    ;;
  *)
    printf '%s\n' '{}'
    ;;
esac
