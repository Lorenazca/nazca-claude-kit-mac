#!/usr/bin/env bash
# lib/state.sh — Per-session capture-tracking state file (v2.2).
#
# Single source of truth for which sessions have been captured already.
# v2.2 dropped cumulative-turn checkpoint and long-session triggers — capture
# now happens only on real SessionEnd + daily cron + voluntary slash + skill.
# State file just needs to remember: "for sid X, what was the file mtime when
# we last captured?" so the daily cron knows what's stale and what's already
# done.
#
# State file: ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/state/feedback-capture.json
#
# Schema (v2.2 — much simpler than v2):
# {
#   "<sid>": {
#     "captured_mtime": <unix epoch seconds>,   # mtime of jsonl when captured
#     "captured_at": "<ISO 8601 UTC>",          # when we captured it
#     "row_id": "<notion page id>"              # which row we PATCHed (for audit)
#   },
#   ...
# }
#
# Bounded: trim entries older than 90 days on each write.
#
# Concurrency: mkdir-based lock (atomic on POSIX, portable mac/linux).
# Lock failure = silent exit 0 (skip; retry next event).
#
# Caller controls strict mode; this file is sourced.

state_file_path() {
  local claude_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  echo "$claude_dir/state/feedback-capture.json"
}

state_lock_dir() {
  local claude_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  echo "$claude_dir/state/.feedback-capture.lock"
}

state_log_warn() {
  local claude_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  local log_dir="$claude_dir/logs"
  mkdir -p "$log_dir" 2>/dev/null || return 0
  echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [state] $*" >> "$log_dir/feedback-hook.log" 2>/dev/null || true
}

state_acquire_lock() {
  local lock; lock=$(state_lock_dir)
  local state_dir; state_dir=$(dirname "$lock")
  mkdir -p "$state_dir" 2>/dev/null || true
  if mkdir "$lock" 2>/dev/null; then
    # shellcheck disable=SC2064
    trap "rmdir '$lock' 2>/dev/null || true" EXIT
    return 0
  else
    state_log_warn "lock held by another process; skipping"
    exit 0
  fi
}

state_release_lock() {
  rmdir "$(state_lock_dir)" 2>/dev/null || true
  trap - EXIT
}

state_load() {
  local sf; sf=$(state_file_path)
  if [ -r "$sf" ] && jq -e . "$sf" >/dev/null 2>&1; then
    cat "$sf"
  else
    if [ -e "$sf" ]; then
      state_log_warn "state file corrupt or unreadable, resetting to {}"
    fi
    echo '{}'
  fi
}

state_save() {
  local json="$1"
  local sf; sf=$(state_file_path)
  local tmp; tmp=$(mktemp "${sf}.XXXXXX")
  printf '%s\n' "$json" > "$tmp"
  mv "$tmp" "$sf"
}

# state_already_captured SID JSONL_MTIME
# Returns 0 (true) if this sid has been captured at or after the given mtime.
# Returns 1 (false) if never captured, or captured but file has been modified
# since (i.e., new content to capture).
#
# Usage:
#   if state_already_captured "$SID" "$MTIME"; then
#     # skip, already up to date
#     exit 0
#   fi
state_already_captured() {
  local sid="$1" mtime="$2"
  local state; state=$(state_load)
  local last_captured
  last_captured=$(echo "$state" | jq -r --arg s "$sid" '.[$s].captured_mtime // empty')
  if [ -z "$last_captured" ]; then
    return 1
  fi
  if [ "$last_captured" -ge "$mtime" ] 2>/dev/null; then
    return 0
  fi
  return 1
}

# state_record_capture SID JSONL_MTIME ROW_ID
# Records that a sid was captured at the given file-mtime, with the resulting
# Notion row id. Trims entries older than 90 days to bound file size.
state_record_capture() {
  local sid="$1" mtime="$2" row_id="$3"
  local now_iso; now_iso=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
  local cutoff_unix; cutoff_unix=$(( $(date +%s) - 90 * 86400 ))

  state_acquire_lock
  local state; state=$(state_load)
  local new_state
  new_state=$(echo "$state" | jq \
    --arg s "$sid" \
    --argjson m "$mtime" \
    --arg r "$row_id" \
    --arg t "$now_iso" \
    --argjson cutoff "$cutoff_unix" '
    # trim old entries
    (with_entries(select(.value.captured_mtime >= $cutoff)))
    # add/update this sid
    | .[$s] = {captured_mtime: $m, captured_at: $t, row_id: $r}
  ')
  state_save "$new_state"
  state_release_lock
}
