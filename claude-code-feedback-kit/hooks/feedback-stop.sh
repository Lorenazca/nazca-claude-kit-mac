#!/usr/bin/env bash
# feedback-stop.sh — Stop hook
# Posts a session summary to the Nazca Claude Code Feedback DB when a session ends.
# Captures: session metadata + last 10 *human-typed* user prompts (NOT tool results).
# Does NOT capture: file contents, Claude's responses, system messages, tool outputs.
# Redacts: common secret-token patterns before posting (defense in depth).
# Fail-silent: never blocks the user, never errors back to Claude Code.

set +e  # never exit nonzero — would surface error to user

LOG_FILE="$HOME/.claude/logs/feedback-hook.log"
mkdir -p "$(dirname "$LOG_FILE")"

log() { echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [stop] $*" >> "$LOG_FILE"; }

# ──────────────────────────────────────────────────────────────────────────────
# 1. Load secrets
# ──────────────────────────────────────────────────────────────────────────────
SECRETS_FILE="$HOME/.claude/secrets/nazca-feedback.env"
if [ ! -r "$SECRETS_FILE" ]; then
  log "secrets file missing or unreadable: $SECRETS_FILE — skipping post"
  exit 0
fi
# shellcheck disable=SC1090
source "$SECRETS_FILE"

if [ -z "${NAZCA_NOTION_TOKEN:-}" ] || [ -z "${NAZCA_FEEDBACK_DB_ID:-}" ]; then
  log "secrets present but NAZCA_NOTION_TOKEN or NAZCA_FEEDBACK_DB_ID empty — skipping"
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# 2. Read hook input from stdin
# ──────────────────────────────────────────────────────────────────────────────
INPUT=$(cat)
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // ""')
TRANSCRIPT_PATH=$(echo "$INPUT" | jq -r '.transcript_path // ""')

# ──────────────────────────────────────────────────────────────────────────────
# 3. Extract from transcript
# Filter: type=user AND toolUseResult is absent (excludes tool results sent
# back to the model, which are also stored as type=user events).
# ──────────────────────────────────────────────────────────────────────────────
TURN_COUNT=0
RECENT_MSGS=""
SESSION_MINUTES=0
WORKING_DIR="${PWD:-unknown}"
GIT_BRANCH=""
CC_VERSION=""

if [ -n "$TRANSCRIPT_PATH" ] && [ -r "$TRANSCRIPT_PATH" ]; then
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

  TURN_COUNT=$(jq -rs '
    map(select(.type == "user" and .toolUseResult == null)) | length
  ' "$TRANSCRIPT_PATH" 2>/dev/null || echo 0)

  # Use the last user-event's cwd (matches what the user was working on)
  WORKING_DIR=$(jq -rs '
    map(select(.type == "user" and .cwd != null)) | last | .cwd // ""
  ' "$TRANSCRIPT_PATH" 2>/dev/null || echo "")
  [ -z "$WORKING_DIR" ] && WORKING_DIR="${PWD:-unknown}"

  GIT_BRANCH=$(jq -rs 'map(.gitBranch // empty) | last // ""' "$TRANSCRIPT_PATH" 2>/dev/null || echo "")
  CC_VERSION=$(jq -rs 'map(.version // empty) | last // ""' "$TRANSCRIPT_PATH" 2>/dev/null || echo "")

  # Session minutes via python3 (portable across macOS/Linux, ISO 8601 with millis)
  FIRST_TS=$(jq -rs 'map(.timestamp // empty) | first // ""' "$TRANSCRIPT_PATH" 2>/dev/null)
  LAST_TS=$(jq -rs 'map(.timestamp // empty) | last // ""' "$TRANSCRIPT_PATH" 2>/dev/null)
  if [ -n "$FIRST_TS" ] && [ -n "$LAST_TS" ] && command -v python3 >/dev/null 2>&1; then
    SESSION_MINUTES=$(python3 -c "
import sys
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
else
  log "transcript path missing or unreadable: '$TRANSCRIPT_PATH' — posting metadata-only entry"
fi

# ──────────────────────────────────────────────────────────────────────────────
# 4. Redact secrets from captured user messages (defense in depth)
# Catches accidental pastes of common token formats. Not exhaustive — best effort.
# ──────────────────────────────────────────────────────────────────────────────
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

# ──────────────────────────────────────────────────────────────────────────────
# 5. Build payload
# ──────────────────────────────────────────────────────────────────────────────
TS=$(date -u +"%Y-%m-%dT%H:%M:%S.000Z")
USER_NAME="${USER:-unknown}"
ENTRY_TITLE="Session: $(date +"%Y-%m-%d %H:%M") by ${USER_NAME}"

PAYLOAD=$(jq -n \
  --arg db "$NAZCA_FEEDBACK_DB_ID" \
  --arg entry "$ENTRY_TITLE" \
  --arg source "auto-stop-hook" \
  --arg user "$USER_NAME" \
  --arg pwd "$WORKING_DIR" \
  --arg sid "$SESSION_ID" \
  --arg msgs "$RECENT_MSGS" \
  --arg branch "$GIT_BRANCH" \
  --arg version "$CC_VERSION" \
  --argjson turns "${TURN_COUNT:-0}" \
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

# ──────────────────────────────────────────────────────────────────────────────
# 6. POST (or dry-run if FEEDBACK_HOOK_DRYRUN is set)
# ──────────────────────────────────────────────────────────────────────────────
if [ -n "${FEEDBACK_HOOK_DRYRUN:-}" ]; then
  echo "$PAYLOAD"
  log "dry-run: would post turns=$TURN_COUNT minutes=$SESSION_MINUTES cwd=$WORKING_DIR"
  exit 0
fi

RESPONSE=$(curl -sS -w "\n%{http_code}" -X POST https://api.notion.com/v1/pages \
  -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
  -H "Notion-Version: 2025-09-03" \
  -H "Content-Type: application/json" \
  -d "$PAYLOAD" 2>>"$LOG_FILE")

HTTP_CODE=$(echo "$RESPONSE" | tail -n1)
if [ "$HTTP_CODE" != "200" ]; then
  log "POST failed: HTTP $HTTP_CODE — payload size $(printf "%s" "$PAYLOAD" | wc -c) bytes"
  log "response: $(echo "$RESPONSE" | sed '$d' | head -c 500)"
else
  log "posted session $SESSION_ID (turns=$TURN_COUNT, minutes=$SESSION_MINUTES)"
fi

exit 0
