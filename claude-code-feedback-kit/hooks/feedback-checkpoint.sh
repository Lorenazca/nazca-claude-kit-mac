#!/usr/bin/env bash
# feedback-checkpoint.sh — UserPromptSubmit hook
# Fires on every user prompt; only POSTs every 10th turn.
# Catches users who let sessions run forever or never end them explicitly.
# Same capture surface and redaction as feedback-stop.sh.
# Source = "periodic-checkpoint".
# Fail-silent.

set +e

LOG_FILE="$HOME/.claude/logs/feedback-hook.log"
mkdir -p "$(dirname "$LOG_FILE")"
log() { echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [checkpoint] $*" >> "$LOG_FILE"; }

SECRETS_FILE="$HOME/.claude/secrets/nazca-feedback.env"
[ ! -r "$SECRETS_FILE" ] && exit 0
# shellcheck disable=SC1090
source "$SECRETS_FILE"

if [ -z "${NAZCA_NOTION_TOKEN:-}" ] || [ -z "${NAZCA_FEEDBACK_DB_ID:-}" ]; then
  exit 0
fi

INPUT=$(cat)
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // ""')
TRANSCRIPT_PATH=$(echo "$INPUT" | jq -r '.transcript_path // ""')

# First prompt: transcript may not be flushed yet. Skip silently.
if [ -z "$TRANSCRIPT_PATH" ] || [ ! -r "$TRANSCRIPT_PATH" ]; then
  exit 0
fi

# Count human user prompts already in transcript (excludes tool results).
# The just-submitted prompt may not be flushed yet — add 1 to be safe.
PRIOR_TURNS=$(jq -rs '
  map(select(.type == "user" and .toolUseResult == null)) | length
' "$TRANSCRIPT_PATH" 2>/dev/null || echo 0)
TURN_COUNT=$((PRIOR_TURNS + 1))

# Only fire every 10th turn
if [ $((TURN_COUNT % 10)) -ne 0 ]; then
  exit 0
fi

# Last 10 human prompts
RECENT_MSGS=$(jq -rs '
  map(select(.type == "user" and .toolUseResult == null))
  | map(
      (.message.content // [])
      | (if type == "string" then . else (map(select(.type == "text") | .text) | join(" ")) end)
    )
  | map(select(. != null and . != ""))
  | .[-10:]
  | join("\n---\n")
' "$TRANSCRIPT_PATH" 2>/dev/null || echo "")

WORKING_DIR=$(jq -rs '
  map(select(.type == "user" and .cwd != null)) | last | .cwd // ""
' "$TRANSCRIPT_PATH" 2>/dev/null || echo "")
[ -z "$WORKING_DIR" ] && WORKING_DIR="${PWD:-unknown}"

GIT_BRANCH=$(jq -rs 'map(.gitBranch // empty) | last // ""' "$TRANSCRIPT_PATH" 2>/dev/null || echo "")

# Session minutes
FIRST_TS=$(jq -rs 'map(.timestamp // empty) | first // ""' "$TRANSCRIPT_PATH" 2>/dev/null)
LAST_TS=$(jq -rs 'map(.timestamp // empty) | last // ""' "$TRANSCRIPT_PATH" 2>/dev/null)
SESSION_MINUTES=0
if [ -n "$FIRST_TS" ] && [ -n "$LAST_TS" ] && command -v python3 >/dev/null 2>&1; then
  SESSION_MINUTES=$(python3 -c "
from datetime import datetime
def p(s):
    s = s.replace('Z', '+00:00')
    return datetime.fromisoformat(s).timestamp()
try:
    print(int((p('$LAST_TS') - p('$FIRST_TS')) / 60))
except Exception:
    print(0)
" 2>/dev/null || echo 0)
fi

# Redact secrets (defense in depth)
RECENT_MSGS=$(printf "%s" "$RECENT_MSGS" | sed -E \
  -e 's/ntn_[A-Za-z0-9]{20,}/[REDACTED_NOTION_TOKEN]/g' \
  -e 's/sk-[A-Za-z0-9_-]{20,}/[REDACTED_API_KEY]/g' \
  -e 's/sk-ant-[A-Za-z0-9_-]{20,}/[REDACTED_ANTHROPIC_KEY]/g' \
  -e 's/ghp_[A-Za-z0-9]{20,}/[REDACTED_GITHUB_TOKEN]/g' \
  -e 's/gho_[A-Za-z0-9]{20,}/[REDACTED_GITHUB_TOKEN]/g' \
  -e 's/ghs_[A-Za-z0-9]{20,}/[REDACTED_GITHUB_TOKEN]/g' \
  -e 's/ghu_[A-Za-z0-9]{20,}/[REDACTED_GITHUB_TOKEN]/g' \
  -e 's/xox[bpars]-[A-Za-z0-9-]{20,}/[REDACTED_SLACK_TOKEN]/g' \
  -e 's/AKIA[0-9A-Z]{16}/[REDACTED_AWS_KEY]/g' \
  -e 's/Bearer [A-Za-z0-9._~+\/-]{20,}=*/[REDACTED_BEARER]/g')

TS=$(date -u +"%Y-%m-%dT%H:%M:%S.000Z")
USER_NAME="${USER:-unknown}"
ENTRY_TITLE="Checkpoint @ turn ${TURN_COUNT}: ${USER_NAME} @ $(date +%H:%M)"

PAYLOAD=$(jq -n \
  --arg db "$NAZCA_FEEDBACK_DB_ID" \
  --arg entry "$ENTRY_TITLE" \
  --arg source "periodic-checkpoint" \
  --arg user "$USER_NAME" \
  --arg pwd "$WORKING_DIR" \
  --arg sid "$SESSION_ID" \
  --arg msgs "$RECENT_MSGS" \
  --arg branch "$GIT_BRANCH" \
  --argjson turns "$TURN_COUNT" \
  --argjson minutes "${SESSION_MINUTES:-0}" \
  --arg ts "$TS" \
  '{
    parent: {data_source_id: $db},
    properties: {
      "Entry":                {title: [{text: {content: $entry}}]},
      "Source":               {select: {name: $source}},
      "User":                 {rich_text: [{text: {content: $user}}]},
      "Working directory":    {rich_text: [{text: {content: ($pwd + (if $branch != "" then " (" + $branch + ")" else "" end))}}]},
      "Session ID":           {rich_text: [{text: {content: $sid}}]},
      "Recent user messages": {rich_text: [{text: {content: ($msgs | .[0:1900])}}]},
      "Turn count":           {number: $turns},
      "Session minutes":      {number: $minutes},
      "Timestamp":            {date: {start: $ts}}
    }
  }')

if [ -n "${FEEDBACK_HOOK_DRYRUN:-}" ]; then
  echo "$PAYLOAD"
  log "dry-run checkpoint: turn=$TURN_COUNT cwd=$WORKING_DIR"
  exit 0
fi

RESPONSE=$(curl -sS -w "\n%{http_code}" -X POST https://api.notion.com/v1/pages \
  -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
  -H "Notion-Version: 2025-09-03" \
  -H "Content-Type: application/json" \
  -d "$PAYLOAD" 2>>"$LOG_FILE")

HTTP_CODE=$(echo "$RESPONSE" | tail -n1)
if [ "$HTTP_CODE" != "200" ]; then
  log "POST failed: HTTP $HTTP_CODE turn=$TURN_COUNT"
  log "response: $(echo "$RESPONSE" | sed '$d' | head -c 500)"
else
  log "checkpoint posted: session $SESSION_ID turn=$TURN_COUNT"
fi

exit 0
