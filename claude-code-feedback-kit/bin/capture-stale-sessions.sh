#!/usr/bin/env bash
# capture-stale-sessions.sh — daily cron job that captures any Claude Code
# sessions that had activity in the last 24 hours but haven't been captured yet.
#
# Runs from launchd (com.nazca.feedback.daily.plist) at 4am daily.
# If the machine was asleep at 4am, launchd retries on next wake.
#
# 4am is LOCAL time (per-user), not UTC. Intentional — each user captures
# their own day's sessions in their own timezone; the session-end hook
# backstops sessions that don't fire under the cron (e.g. laptop asleep at 4am).
# Don't "fix" this to UTC.
#
# Logic:
#   1. Find all .jsonl files under ~/.claude-legrand/projects/* modified
#      in the last 26 hours (24 + slack).
#   2. For each: check state file. If sid not captured at this mtime, capture.
#   3. Idempotent — re-running the same day is a no-op (state file dedups).
#   4. Subagent filter happens inside lib/feedback-capture.sh.
#
# Required env (sourced from secrets file):
#   NAZCA_NOTION_TOKEN, NAZCA_FEEDBACK_DB_ID, NAZCA_FEEDBACK_USER,
#   NAZCA_FEEDBACK_TRANSCRIPT
#
# Usage:
#   bash capture-stale-sessions.sh           # normal operation
#   bash capture-stale-sessions.sh --dryrun  # show what would capture, don't POST
#   bash capture-stale-sessions.sh --since=N # change "stale window" (default 26 hours)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LIB_DIR="$KIT_DIR/lib"
CAPTURE_SCRIPT="$LIB_DIR/feedback-capture.sh"

# Or, when installed: lib lives at $CLAUDE_CONFIG_DIR/lib/.
INSTALLED_LIB_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/lib"
if [ -f "$INSTALLED_LIB_DIR/feedback-capture.sh" ]; then
  LIB_DIR="$INSTALLED_LIB_DIR"
  CAPTURE_SCRIPT="$LIB_DIR/feedback-capture.sh"
fi

# Args
DRYRUN_FLAG=""
SINCE_HOURS=26
for arg in "$@"; do
  case "$arg" in
    --dryrun|--dry-run) DRYRUN_FLAG="1" ;;
    --since=*) SINCE_HOURS="${arg#--since=}" ;;
    -h|--help)
      echo "Usage: $0 [--dryrun] [--since=N]"
      echo "  --dryrun     Print payloads instead of POSTing"
      echo "  --since=N    Hours back to scan (default 26)"
      exit 0 ;;
    *) echo "Unknown flag: $arg" >&2; exit 1 ;;
  esac
done

CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
PROJECTS_DIR="$CLAUDE_DIR/projects"
LOG_FILE="$CLAUDE_DIR/logs/feedback-hook.log"
mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true

log_cron() {
  echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [cron] $*" >> "$LOG_FILE" 2>/dev/null || true
}

if [ ! -d "$PROJECTS_DIR" ]; then
  log_cron "no projects dir at $PROJECTS_DIR; nothing to capture"
  exit 0
fi

log_cron "scan begin (since ${SINCE_HOURS}h ago, dryrun=${DRYRUN_FLAG:-0})"

# Find .jsonl files modified in the last N hours.
# `-mmin -X` works on both BSD (macOS) and GNU find — N minutes.
SINCE_MIN=$((SINCE_HOURS * 60))

found=0
captured=0
errored=0

while IFS= read -r jsonl; do
  found=$((found + 1))
  log_cron "candidate: $jsonl"

  # Set source override so feedback-capture.sh marks rows as auto-daily-cron
  # (rather than the default auto-session-end).
  if [ -n "$DRYRUN_FLAG" ]; then
    if NAZCA_FEEDBACK_SOURCE="auto-daily-cron" FEEDBACK_HOOK_DRYRUN=1 bash "$CAPTURE_SCRIPT" "$jsonl" >/dev/null 2>&1; then
      captured=$((captured + 1))
    else
      errored=$((errored + 1))
    fi
  else
    if NAZCA_FEEDBACK_SOURCE="auto-daily-cron" bash "$CAPTURE_SCRIPT" "$jsonl" >/dev/null 2>&1; then
      captured=$((captured + 1))
    else
      errored=$((errored + 1))
    fi
  fi
done < <(find "$PROJECTS_DIR" -type f -name "*.jsonl" -mmin "-$SINCE_MIN" 2>/dev/null)

log_cron "scan end — found=$found, captured/skipped-via-state=$captured, errored=$errored"
