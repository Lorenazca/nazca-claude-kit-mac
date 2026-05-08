#!/usr/bin/env bash
# lib/feedback-capture.sh — Single capture function for v2.2.
#
# Used by:
#   - hooks/feedback-session-end.sh (SessionEnd event)
#   - bin/capture-stale-sessions.sh (daily cron)
#
# Both call this with a single argument: the path to a JSONL transcript file.
# The function:
#   1. Extracts conversation-only text (drops tool ceremony)
#   2. Tail-truncates to ≤200KB if needed
#   3. Builds a Notion payload with Conversation rich_text multi-element
#   4. Validates against schema.json allowlists
#   5. POSTs via integration token (or DRYRUN to stdout)
#   6. Records capture in state file (sid → mtime → row_id)
#
# Required env (sourced from $CLAUDE_CONFIG_DIR/secrets/nazca-feedback.env):
#   NAZCA_NOTION_TOKEN, NAZCA_FEEDBACK_DB_ID, NAZCA_FEEDBACK_USER,
#   NAZCA_FEEDBACK_TRANSCRIPT (full|metadata|off)
#
# Optional env:
#   FEEDBACK_HOOK_DRYRUN=1                — print payload, don't POST
#   NAZCA_FEEDBACK_SOURCE=<value>         — override Source field (e.g.,
#                                            "auto-daily-cron" for cron path)
#
# Recursion-impossibility: this script invokes ONLY bash, jq, curl, python3,
# file I/O. No `claude` invocations.

set -euo pipefail

# ──────────────────────────────────────────────────────────────────────────────
# Recursion guard (defense-in-depth — v2.2 doesn't call claude, but still).
# ──────────────────────────────────────────────────────────────────────────────
if [ -n "${_NAZCA_FEEDBACK_HOOK_RUNNING:-}" ]; then
  exit 0
fi
export _NAZCA_FEEDBACK_HOOK_RUNNING=1

# ──────────────────────────────────────────────────────────────────────────────
# Resolve paths
# ──────────────────────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT_LIB_DIR="$SCRIPT_DIR"
KIT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SCHEMA_FILE="${SCHEMA_FILE:-$KIT_DIR/notion/schema.json}"

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SECRETS_FILE="$CLAUDE_DIR/secrets/nazca-feedback.env"
LOG_DIR="$CLAUDE_DIR/logs"
mkdir -p "$LOG_DIR" 2>/dev/null || true
LOG_FILE="$LOG_DIR/feedback-hook.log"

CONVERSATION_MAX_CHARS=200000  # tail-truncate if larger; ~Notion property cap

log() {
  echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [capture] $*" >> "$LOG_FILE" 2>/dev/null || true
}

# ──────────────────────────────────────────────────────────────────────────────
# Source secrets
# ──────────────────────────────────────────────────────────────────────────────
if [ -f "$SECRETS_FILE" ]; then
  # shellcheck disable=SC1090
  source "$SECRETS_FILE"
fi

TOKEN="${NAZCA_NOTION_TOKEN:-}"
DB_ID="${NAZCA_FEEDBACK_DB_ID:-}"
USER_NAME="${NAZCA_FEEDBACK_USER:-${USER:-unknown}}"
TRANSCRIPT_MODE="${NAZCA_FEEDBACK_TRANSCRIPT:-full}"
SOURCE_OVERRIDE="${NAZCA_FEEDBACK_SOURCE:-}"

# Off mode — short-circuit
if [ "$TRANSCRIPT_MODE" = "off" ]; then
  log "TRANSCRIPT=off; skip"
  exit 0
fi

# Read first arg = transcript path. Single arg only — no modes.
TRANSCRIPT_PATH="${1:-}"
if [ -z "$TRANSCRIPT_PATH" ]; then
  # Read from stdin JSON (hook context)
  HOOK_INPUT="$(cat || true)"
  if [ -n "$HOOK_INPUT" ]; then
    TRANSCRIPT_PATH=$(echo "$HOOK_INPUT" | jq -r '.transcript_path // empty' 2>/dev/null || echo "")
    SESSION_ID_FROM_INPUT=$(echo "$HOOK_INPUT" | jq -r '.session_id // empty' 2>/dev/null || echo "")
  fi
fi

if [ -z "$TRANSCRIPT_PATH" ] || [ ! -r "$TRANSCRIPT_PATH" ]; then
  log "no usable transcript path; skip"
  exit 0
fi

# Skip if not configured
if [ -z "$TOKEN" ] || [ -z "$DB_ID" ]; then
  log "missing token or DB_ID; skip"
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# Source libs
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck source=lib/state.sh
source "$KIT_LIB_DIR/state.sh"
# shellcheck source=lib/notion.sh
source "$KIT_LIB_DIR/notion.sh"

# ──────────────────────────────────────────────────────────────────────────────
# Derive sid from filename (e.g., ac44edb9-....jsonl → ac44edb9-...)
# ──────────────────────────────────────────────────────────────────────────────
TRANSCRIPT_BASENAME=$(basename "$TRANSCRIPT_PATH" .jsonl)
SESSION_ID="${SESSION_ID_FROM_INPUT:-$TRANSCRIPT_BASENAME}"

# Get file mtime (POSIX-portable)
JSONL_MTIME=$(python3 -c "import os, sys; print(int(os.path.getmtime(sys.argv[1])))" "$TRANSCRIPT_PATH" 2>/dev/null || echo 0)

# Idempotency: if already captured at this mtime, skip
if state_already_captured "$SESSION_ID" "$JSONL_MTIME"; then
  log "skip (sid=$SESSION_ID already captured at mtime=$JSONL_MTIME)"
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# Compute metadata from transcript
# ──────────────────────────────────────────────────────────────────────────────
# User-prompt count (turns)
TURN_COUNT=$(jq -s '[.[] | select(.type == "user" and .toolUseResult == null)] | length' "$TRANSCRIPT_PATH" 2>/dev/null || echo 0)

# Session start (first event timestamp) → duration
SESSION_START_ISO=$(jq -s 'first(.[] | select(.timestamp != null) | .timestamp)' "$TRANSCRIPT_PATH" 2>/dev/null | tr -d '"' || echo "")
SESSION_END_ISO=$(jq -s 'last(.[] | select(.timestamp != null) | .timestamp)' "$TRANSCRIPT_PATH" 2>/dev/null | tr -d '"' || echo "")

DURATION_MIN=0
if [ -n "$SESSION_START_ISO" ] && [ "$SESSION_START_ISO" != "null" ]; then
  DURATION_MIN=$(python3 -c "
import sys, datetime
try:
    start = datetime.datetime.fromisoformat(sys.argv[1].replace('Z', '+00:00'))
    end = datetime.datetime.fromisoformat(sys.argv[2].replace('Z', '+00:00')) if sys.argv[2] not in ('', 'null') else datetime.datetime.now(datetime.timezone.utc)
    print(int((end - start).total_seconds() / 60))
except Exception:
    print(0)
" "$SESSION_START_ISO" "${SESSION_END_ISO:-}" 2>/dev/null || echo 0)
fi

# CWD from first event with cwd
CWD_FROM_TRANSCRIPT=$(jq -s 'first(.[] | select(.cwd != null) | .cwd)' "$TRANSCRIPT_PATH" 2>/dev/null | tr -d '"' || echo "")
CWD="${CWD_FROM_TRANSCRIPT:-${PWD:-}}"
if [ "$CWD" = "null" ]; then CWD="${PWD:-}"; fi

NOW_ISO=$(date -u +"%Y-%m-%dT%H:%M:%S.000Z")

# ──────────────────────────────────────────────────────────────────────────────
# Determine Source value
# ──────────────────────────────────────────────────────────────────────────────
# Default: auto-session-end (called from session-end hook).
# Override: NAZCA_FEEDBACK_SOURCE env var (cron uses "auto-daily-cron").
SOURCE_VAL="${SOURCE_OVERRIDE:-auto-session-end}"

# ──────────────────────────────────────────────────────────────────────────────
# Subagent filter — skip captures for sub-session transcripts
# ──────────────────────────────────────────────────────────────────────────────
# Subagents (Agent tool, Explore, dispatched workers) write JSONL files at
# .../subagents/agent-*.jsonl alongside the parent session. They are NOT the
# user's "session" from the user's perspective — capturing them produces noisy
# rows that flood the DB.
#
# Two-layer filter:
#   1) Path-based: explicit subagent directory or "agent-" basename → always skip
#   2) Heuristic: tiny session (<3 turns AND <1 min) → skip as ephemeral
case "$TRANSCRIPT_PATH" in
  */subagents/*|*agent-*.jsonl)
    log "skip subagent transcript by path (sid=$SESSION_ID, path=$TRANSCRIPT_PATH)"
    state_record_capture "$SESSION_ID" "$JSONL_MTIME" "skipped-subagent-path"
    exit 0
    ;;
esac

if [ "$TURN_COUNT" -lt 3 ] && [ "$DURATION_MIN" -lt 1 ]; then
  log "skip subagent-like session by heuristic (sid=$SESSION_ID, turns=$TURN_COUNT, mins=$DURATION_MIN)"
  state_record_capture "$SESSION_ID" "$JSONL_MTIME" "skipped-subagent-heuristic"
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# Extract conversation-only text (or empty if metadata mode)
# ──────────────────────────────────────────────────────────────────────────────
CONVERSATION_TEXT=""
CONVERSATION_CHARS=0

if [ "$TRANSCRIPT_MODE" = "full" ]; then
  CONVERSATION_TEXT=$(python3 "$KIT_LIB_DIR/conversation-extract.py" "$TRANSCRIPT_PATH" --max-chars "$CONVERSATION_MAX_CHARS" 2>/dev/null || echo "")
  # Apply baseline redaction
  CONVERSATION_TEXT=$(notion_redact "$CONVERSATION_TEXT")
  CONVERSATION_CHARS=${#CONVERSATION_TEXT}
fi

# Detect language
LANG="unknown"
if [ -n "$CONVERSATION_TEXT" ]; then
  SAMPLE="${CONVERSATION_TEXT:0:5000}"
  ES_HITS=$(echo "$SAMPLE" | grep -ciE '\b(qué|cómo|por qué|funcion|hola|gracias|necesito|quiero|está|son|para|esto|eso|aquí)\b' || true)
  EN_HITS=$(echo "$SAMPLE" | grep -ciE '\b(the|is|and|what|how|why|need|want|this|that|here)\b' || true)
  if [ "$ES_HITS" -gt 3 ] && [ "$EN_HITS" -gt 3 ]; then
    LANG="mixed"
  elif [ "$ES_HITS" -gt 3 ]; then
    LANG="es"
  elif [ "$EN_HITS" -gt 3 ]; then
    LANG="en"
  fi
fi

# Title
DATE_HHMM=$(date +"%Y-%m-%d %H:%M")
case "$SOURCE_VAL" in
  auto-session-end)  ENTRY_TITLE="Session: ${DATE_HHMM} by ${USER_NAME}" ;;
  auto-daily-cron)   ENTRY_TITLE="Daily capture: ${DATE_HHMM} by ${USER_NAME} (sid ${SESSION_ID:0:8})" ;;
  *)                 ENTRY_TITLE="Capture: ${DATE_HHMM} by ${USER_NAME}" ;;
esac

# ──────────────────────────────────────────────────────────────────────────────
# Build Conversation rich_text as multi-element array (each element ≤2000 chars)
# ──────────────────────────────────────────────────────────────────────────────
# Notion rich_text caps each element at 2000 chars. We chunk into ≤1900-char
# elements within ONE rich_text array under ONE property. Up to 100 elements
# = 190,000 chars. We've already truncated to 200K above; ensure ≤100 elems.
CONVERSATION_RICH_TEXT_JSON='[]'
if [ "$CONVERSATION_CHARS" -gt 0 ]; then
  CONVERSATION_RICH_TEXT_JSON=$(python3 -c "
import sys, json
text = sys.stdin.read()
WINDOW = 1900
chunks = [text[i:i+WINDOW] for i in range(0, len(text), WINDOW)]
# Cap at 100 elements per Notion rich_text array limit
chunks = chunks[:100]
out = [{'type': 'text', 'text': {'content': c}} for c in chunks]
print(json.dumps(out))
" <<< "$CONVERSATION_TEXT")
fi

# ──────────────────────────────────────────────────────────────────────────────
# Build full payload
# ──────────────────────────────────────────────────────────────────────────────
PAYLOAD=$(jq -n \
  --arg db_id "$DB_ID" \
  --arg entry "$ENTRY_TITLE" \
  --arg source "$SOURCE_VAL" \
  --arg user "$USER_NAME" \
  --arg sid "$SESSION_ID" \
  --argjson turn "$TURN_COUNT" \
  --argjson minutes "$DURATION_MIN" \
  --arg created "$NOW_ISO" \
  --arg cwd "$CWD" \
  --argjson conv_rich_text "$CONVERSATION_RICH_TEXT_JSON" \
  --argjson chars "$CONVERSATION_CHARS" \
  --arg lang "$LANG" \
  '{
    parent: {data_source_id: $db_id},
    properties: {
      "Entry":              {title: [{type: "text", text: {content: $entry}}]},
      "Source":             {select: {name: $source}},
      "Summary status":     {select: {name: "pending"}},
      "User":               {rich_text: [{type: "text", text: {content: $user}}]},
      "Session ID":         {rich_text: [{type: "text", text: {content: $sid}}]},
      "Turn count":         {number: $turn},
      "Session minutes":    {number: $minutes},
      "Created at":         {date: {start: $created}},
      "Working directory":  {rich_text: [{type: "text", text: {content: $cwd}}]},
      "Conversation":       {rich_text: $conv_rich_text},
      "Conversation chars": {number: $chars},
      "Language detected":  {select: {name: $lang}}
    }
  }')

# Validate
if ! VAL_OUT=$(notion_validate_payload "$PAYLOAD" "$SCHEMA_FILE" 2>&1); then
  log "payload validation failed: $VAL_OUT"
  exit 1
fi

# DRYRUN
if [ -n "${FEEDBACK_HOOK_DRYRUN:-}" ]; then
  echo "==BEGIN PAYLOAD=="
  echo "$PAYLOAD"
  echo "==END PAYLOAD=="
  echo "==SOURCE== $SOURCE_VAL"
  echo "==SESSION_ID== $SESSION_ID"
  echo "==TURN_COUNT== $TURN_COUNT"
  echo "==DURATION_MIN== $DURATION_MIN"
  echo "==CONVERSATION_CHARS== $CONVERSATION_CHARS"
  echo "==TRANSCRIPT_MODE== $TRANSCRIPT_MODE"
  log "DRYRUN payload printed (sid=$SESSION_ID, source=$SOURCE_VAL, conv_chars=$CONVERSATION_CHARS)"
  state_record_capture "$SESSION_ID" "$JSONL_MTIME" "dryrun"
  exit 0
fi

# POST
PAGE_ID=$(notion_create_page "$PAYLOAD")
if [ -z "$PAGE_ID" ]; then
  log "POST failed (sid=$SESSION_ID, source=$SOURCE_VAL)"
  exit 1
fi

# Record in state
state_record_capture "$SESSION_ID" "$JSONL_MTIME" "$PAGE_ID"

log "posted (sid=$SESSION_ID, source=$SOURCE_VAL, page=$PAGE_ID, conv_chars=$CONVERSATION_CHARS, turns=$TURN_COUNT, mins=$DURATION_MIN, transcript_mode=$TRANSCRIPT_MODE)"
