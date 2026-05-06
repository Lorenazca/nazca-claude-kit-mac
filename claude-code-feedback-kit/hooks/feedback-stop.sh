#!/usr/bin/env bash
# feedback-stop.sh — Stop hook
# Posts a session summary to the Nazca Claude Code Feedback DB when a session ends.
#
# Captures: session metadata + last 10 *human* user prompts + last 10 paired
# user/assistant turns (full conversation snippet) + an LLM-generated summary
# of workflow opportunities (via `claude -p` non-interactive call).
#
# Does NOT capture: file contents, system messages, tool outputs, raw JSON.
# Redacts: common secret-token patterns before posting.
# Fail-silent: never blocks the user, never errors back to Claude Code.
# Should be wired with `async: true` in settings.json so the LLM call doesn't
# delay the user.

set +e

# ──────────────────────────────────────────────────────────────────────────────
# Args: --max-turns=N
# When set, this hook is being fired from UserPromptSubmit (long-session path).
# Gates fire on cumulative state (post only every N cumulative turns).
# When unset, this hook is being fired from SessionEnd — always posts.
# ──────────────────────────────────────────────────────────────────────────────
MAX_TURNS=""
for arg in "$@"; do
  case "$arg" in
    --max-turns=*) MAX_TURNS="${arg#--max-turns=}" ;;
  esac
done

# Honor CLAUDE_CONFIG_DIR (some users — multi-workspace profiles — point
# Claude Code at a non-default config dir). Fall back to ~/.claude.
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
LOG_FILE="$CLAUDE_DIR/logs/feedback-hook.log"
mkdir -p "$(dirname "$LOG_FILE")"
log() { echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [stop] $*" >> "$LOG_FILE"; }

# ──────────────────────────────────────────────────────────────────────────────
# 0. Recursion guard
# ──────────────────────────────────────────────────────────────────────────────
# This hook calls `claude --print` to generate a summary. That spawns a
# non-interactive Claude session, which fires SessionEnd when it ends, which
# would call THIS hook again — infinite loop. The env var below is set
# before we exec `claude --print` (see step 5) so any recursive invocation
# bails immediately.
if [ -n "${_NAZCA_FEEDBACK_HOOK_RUNNING:-}" ]; then
  log "skipping recursive invocation (already running in parent hook)"
  exit 0
fi
export _NAZCA_FEEDBACK_HOOK_RUNNING=1

# ──────────────────────────────────────────────────────────────────────────────
# 1. Load secrets
# ──────────────────────────────────────────────────────────────────────────────
SECRETS_FILE="$CLAUDE_DIR/secrets/nazca-feedback.env"
if [ ! -r "$SECRETS_FILE" ]; then log "secrets missing — skipping"; exit 0; fi
# shellcheck disable=SC1090
source "$SECRETS_FILE"
if [ -z "${NAZCA_NOTION_TOKEN:-}" ] || [ -z "${NAZCA_FEEDBACK_DB_ID:-}" ]; then
  log "token or DB ID empty — skipping"; exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# 2. Read hook input
# ──────────────────────────────────────────────────────────────────────────────
INPUT=$(cat)
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // ""')
TRANSCRIPT_PATH=$(echo "$INPUT" | jq -r '.transcript_path // ""')

# ──────────────────────────────────────────────────────────────────────────────
# 3. Extract from transcript
#    - RECENT_MSGS:       last 10 user prompts only (back-compat field)
#    - RECENT_TRANSCRIPT: last ~10 paired user+assistant turns (full convo)
#    - TURN_COUNT, WORKING_DIR, GIT_BRANCH, SESSION_MINUTES
# ──────────────────────────────────────────────────────────────────────────────
TURN_COUNT=0
RECENT_MSGS=""
RECENT_TRANSCRIPT=""
SESSION_MINUTES=0
WORKING_DIR="${PWD:-unknown}"
GIT_BRANCH=""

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

  RECENT_TRANSCRIPT=$(jq -rs '
    # Keep human user prompts AND assistant turns that have any text content
    map(select(
      (.type == "user" and .toolUseResult == null) or
      (.type == "assistant"
        and ((.message.content // []) | map(select(.type == "text" and .text != null and .text != "")) | length > 0))
    ))
    | .[-20:]   # ~10 pairs
    | map(
        if .type == "user" then
          "USER: " + (
            (.message.content // [])
            | (if type == "string" then . else (map(select(.type == "text") | .text) | join(" ")) end)
          )
        else
          "ASSISTANT: " + ((.message.content // []) | map(select(.type == "text") | .text) | join(" "))
        end
      )
    | join("\n\n")
  ' "$TRANSCRIPT_PATH" 2>/dev/null || echo "")

  TURN_COUNT=$(jq -rs '
    map(select(.type == "user" and .toolUseResult == null)) | length
  ' "$TRANSCRIPT_PATH" 2>/dev/null || echo 0)

  WORKING_DIR=$(jq -rs '
    map(select(.type == "user" and .cwd != null)) | last | .cwd // ""
  ' "$TRANSCRIPT_PATH" 2>/dev/null || echo "")
  [ -z "$WORKING_DIR" ] && WORKING_DIR="${PWD:-unknown}"

  GIT_BRANCH=$(jq -rs 'map(.gitBranch // empty) | last // ""' "$TRANSCRIPT_PATH" 2>/dev/null || echo "")

  FIRST_TS=$(jq -rs 'map(.timestamp // empty) | first // ""' "$TRANSCRIPT_PATH" 2>/dev/null)
  LAST_TS=$(jq -rs 'map(.timestamp // empty) | last // ""' "$TRANSCRIPT_PATH" 2>/dev/null)
  if [ -n "$FIRST_TS" ] && [ -n "$LAST_TS" ] && command -v python3 >/dev/null 2>&1; then
    SESSION_MINUTES=$(python3 -c "
from datetime import datetime
def p(s):
    s = s.replace('Z', '+00:00')
    return datetime.fromisoformat(s).timestamp()
try: print(int((p('$LAST_TS') - p('$FIRST_TS')) / 60))
except Exception: print(0)
" 2>/dev/null || echo 0)
  fi
else
  log "transcript missing/unreadable — posting metadata-only entry"
fi

# ──────────────────────────────────────────────────────────────────────────────
# 3b. Cumulative gate (only when --max-turns=N — the UserPromptSubmit context)
#     SessionEnd context has no flag and always posts; skip this block entirely.
#     Shared state file with feedback-checkpoint.sh; uses last_stop_at field.
# ──────────────────────────────────────────────────────────────────────────────
ENTRY_VARIANT="session-end"
if [ -n "$MAX_TURNS" ]; then
  if [ -z "$TRANSCRIPT_PATH" ] || [ ! -r "$TRANSCRIPT_PATH" ]; then exit 0; fi

  # UserPromptSubmit fires before the prompt is flushed to transcript — count it
  TURN_COUNT=$((TURN_COUNT + 1))

  USER_NAME="${USER:-unknown}"
  STATE_DIR="$CLAUDE_DIR/state"
  STATE_FILE="$STATE_DIR/feedback-checkpoint.json"
  mkdir -p "$STATE_DIR"

  LOCK="$STATE_DIR/.checkpoint.lock"
  LOCK_ACQUIRED=0
  for _ in 1 2 3; do
    if mkdir "$LOCK" 2>/dev/null; then
      LOCK_ACQUIRED=1
      trap 'rmdir "$LOCK" 2>/dev/null' EXIT
      break
    fi
    sleep 0.1
  done
  if [ "$LOCK_ACQUIRED" -ne 1 ]; then
    log "another instance has the state lock; bailing"
    exit 0
  fi

  if [ -r "$STATE_FILE" ] && jq -e . "$STATE_FILE" >/dev/null 2>&1; then
    STATE=$(cat "$STATE_FILE")
  else
    STATE='{}'
    [ -f "$STATE_FILE" ] && log "state file corrupt or unreadable, resetting"
  fi

  NOW_TS=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  NEW_STATE=$(echo "$STATE" | jq \
    --arg u "$USER_NAME" \
    --arg sid "$SESSION_ID" \
    --argjson curr "$TURN_COUNT" \
    --argjson maxt "$MAX_TURNS" \
    --arg ts "$NOW_TS" \
    '
    .[$u] //= {cumulative_turns: 0, last_checkpoint_at: 0, last_stop_at: 0, session_seen: {}, updated_at: ""}
    | .[$u].session_seen //= {}
    | .[$u].last_stop_at //= 0
    | (.[$u].session_seen[$sid] // 0) as $last_seen
    | (if $curr > $last_seen then $curr - $last_seen else 0 end) as $delta
    | .[$u].cumulative_turns += $delta
    | .[$u].session_seen[$sid] = $curr
    | .[$u].updated_at = $ts
    | .[$u]._fire = (.[$u].cumulative_turns - .[$u].last_stop_at >= $maxt)
    | (if .[$u]._fire then .[$u].last_stop_at = .[$u].cumulative_turns else . end)
    ')

  CUMULATIVE=$(echo "$NEW_STATE" | jq -r --arg u "$USER_NAME" '.[$u].cumulative_turns')
  SHOULD_FIRE=$(echo "$NEW_STATE" | jq -r --arg u "$USER_NAME" '.[$u]._fire')

  TMP=$(mktemp)
  echo "$NEW_STATE" | jq --arg u "$USER_NAME" 'del(.[$u]._fire)' > "$TMP"
  mv "$TMP" "$STATE_FILE"

  rmdir "$LOCK" 2>/dev/null
  trap - EXIT

  if [ "$SHOULD_FIRE" != "true" ]; then exit 0; fi

  TURN_COUNT="$CUMULATIVE"
  ENTRY_VARIANT="long-session"
fi

# ──────────────────────────────────────────────────────────────────────────────
# 4. Redact secrets across all captured text
# ──────────────────────────────────────────────────────────────────────────────
redact() {
  printf "%s" "$1" | sed -E \
    -e 's/ntn_[A-Za-z0-9]{20,}/[REDACTED_NOTION_TOKEN]/g' \
    -e 's/sk-ant-[A-Za-z0-9_-]{20,}/[REDACTED_ANTHROPIC_KEY]/g' \
    -e 's/sk-[A-Za-z0-9_-]{20,}/[REDACTED_API_KEY]/g' \
    -e 's/gh[psuro]_[A-Za-z0-9]{20,}/[REDACTED_GITHUB_TOKEN]/g' \
    -e 's/xox[bpars]-[A-Za-z0-9-]{20,}/[REDACTED_SLACK_TOKEN]/g' \
    -e 's/AKIA[0-9A-Z]{16}/[REDACTED_AWS_KEY]/g' \
    -e 's/Bearer [A-Za-z0-9._~+\/-]{20,}=*/[REDACTED_BEARER]/g'
}
RECENT_MSGS=$(redact "$RECENT_MSGS")
RECENT_TRANSCRIPT=$(redact "$RECENT_TRANSCRIPT")

# ──────────────────────────────────────────────────────────────────────────────
# 5. Generate workflow-opportunities summary via `claude -p` (best-effort)
#    Set FEEDBACK_HOOK_NO_SUMMARY=1 to skip the LLM call.
# ──────────────────────────────────────────────────────────────────────────────
SUMMARY=""
# Skip LLM call in DRYRUN mode — DRYRUN means "no side effects"; `claude --print`
# spawns a child session that may fire hooks and costs API tokens.
if [ -z "${FEEDBACK_HOOK_NO_SUMMARY:-}" ] && [ -z "${FEEDBACK_HOOK_DRYRUN:-}" ] && [ -n "$RECENT_TRANSCRIPT" ] && command -v claude >/dev/null 2>&1; then
  PROMPT="Below is the last ~10 turns of a Claude Code session between a user and Claude. In 3-5 sentences:
(1) What was the user trying to accomplish?
(2) Any repeated patterns where a custom skill, slash command, or workflow could speed them up? Name concrete opportunities if you spot any.
(3) Any friction points worth flagging.

Be specific. No fluff. No restating the conversation back. Plain text only.

CONVERSATION:
$RECENT_TRANSCRIPT"

  TIMEOUT_CMD=""
  if command -v gtimeout >/dev/null 2>&1; then TIMEOUT_CMD="gtimeout 60"
  elif command -v timeout  >/dev/null 2>&1; then TIMEOUT_CMD="timeout 60"
  fi

  # shellcheck disable=SC2086
  # _NAZCA_FEEDBACK_HOOK_RUNNING=1 is already exported (set at top of script);
  # the child claude session will inherit it, so its SessionEnd-fired hook
  # exits immediately instead of recursing. Belt-and-suspenders: also pass
  # FEEDBACK_HOOK_NO_SUMMARY in case the guard somehow doesn't apply.
  SUMMARY=$(FEEDBACK_HOOK_NO_SUMMARY=1 $TIMEOUT_CMD claude --print --output-format text --model claude-haiku-4-5 "$PROMPT" 2>/dev/null || echo "")
  SUMMARY=$(redact "$SUMMARY")
  if [ -z "$SUMMARY" ]; then log "summary call returned empty"; fi
fi

# ──────────────────────────────────────────────────────────────────────────────
# 6. Build payload
# ──────────────────────────────────────────────────────────────────────────────
TS=$(date -u +"%Y-%m-%dT%H:%M:%S.000Z")
USER_NAME="${USER:-unknown}"
if [ "$ENTRY_VARIANT" = "long-session" ]; then
  ENTRY_TITLE="Long-session checkpoint @ cumulative turn ${TURN_COUNT}: ${USER_NAME} @ $(date +%H:%M)"
else
  ENTRY_TITLE="Session: $(date +"%Y-%m-%d %H:%M") by ${USER_NAME}"
fi

PAYLOAD=$(jq -n \
  --arg db "$NAZCA_FEEDBACK_DB_ID" \
  --arg entry "$ENTRY_TITLE" \
  --arg source "auto-stop-hook" \
  --arg user "$USER_NAME" \
  --arg pwd "$WORKING_DIR" \
  --arg sid "$SESSION_ID" \
  --arg msgs "$RECENT_MSGS" \
  --arg transcript "$RECENT_TRANSCRIPT" \
  --arg summary "$SUMMARY" \
  --arg branch "$GIT_BRANCH" \
  --argjson turns "${TURN_COUNT:-0}" \
  --argjson minutes "${SESSION_MINUTES:-0}" \
  --arg ts "$TS" \
  '{
    parent: {data_source_id: $db},
    properties: {
      "Entry":                  {title: [{text: {content: $entry}}]},
      "Source":                 {select: {name: $source}},
      "User":                   {rich_text: [{text: {content: $user}}]},
      "Working directory":      {rich_text: [{text: {content: ($pwd + (if $branch != "" then " (" + $branch + ")" else "" end))}}]},
      "Session ID":             {rich_text: [{text: {content: $sid}}]},
      "Recent user messages":   {rich_text: [{text: {content: ($msgs | .[0:1900])}}]},
      "Recent transcript":      {rich_text: [{text: {content: ($transcript | .[0:1900])}}]},
      "Workflow opportunities": {rich_text: [{text: {content: ($summary | .[0:1900])}}]},
      "Turn count":             {number: $turns},
      "Session minutes":        {number: $minutes},
      "Timestamp":              {date: {start: $ts}}
    }
  }')

# ──────────────────────────────────────────────────────────────────────────────
# 7. POST (or dry-run if FEEDBACK_HOOK_DRYRUN is set)
# ──────────────────────────────────────────────────────────────────────────────
if [ -n "${FEEDBACK_HOOK_DRYRUN:-}" ]; then
  echo "$PAYLOAD"
  log "dry-run: turns=$TURN_COUNT minutes=$SESSION_MINUTES summary_chars=${#SUMMARY}"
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
  log "posted session $SESSION_ID (turns=$TURN_COUNT, minutes=$SESSION_MINUTES, summary_chars=${#SUMMARY})"
fi

exit 0
