#!/usr/bin/env bash
# lib.sh — shared helpers for the Nazca Feedback Kit QA suite.
#
# Every test runs in a per-test sandbox: HOME=$SANDBOX, CLAUDE_CONFIG_DIR=$SANDBOX/.claude,
# fake secrets file, fake claude binary stubbed via PATH. Hooks honor
# CLAUDE_CONFIG_DIR so they read/write only inside the sandbox tree.
# All hook fires use FEEDBACK_HOOK_DRYRUN=1 to print payloads instead of POSTing.

# shellcheck disable=SC2034  # vars are read by sourcing scripts
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
HOOKS_DIR="$KIT_DIR/hooks"
FIXTURES_DIR="$TESTS_DIR/fixtures"
STUBS_DIR="$TESTS_DIR/stubs"

SANDBOX=""
ORIG_PATH="$PATH"
ORIG_HOME="${HOME:-}"
ORIG_CLAUDE_CONFIG_DIR="${CLAUDE_CONFIG_DIR:-}"

setup_sandbox() {
  SANDBOX="$(mktemp -d -t nazca-qa.XXXXXX)"
  export HOME="$SANDBOX"
  export CLAUDE_CONFIG_DIR="$SANDBOX/.claude"
  mkdir -p \
    "$CLAUDE_CONFIG_DIR/secrets" \
    "$CLAUDE_CONFIG_DIR/logs" \
    "$CLAUDE_CONFIG_DIR/state" \
    "$CLAUDE_CONFIG_DIR/hooks"

  cat > "$CLAUDE_CONFIG_DIR/secrets/nazca-feedback.env" <<'EOF'
export NAZCA_NOTION_TOKEN="ntn_FAKE"
export NAZCA_FEEDBACK_DB_ID="fake-ds-id"
EOF
  chmod 600 "$CLAUDE_CONFIG_DIR/secrets/nazca-feedback.env"
  printf '%s' "$SANDBOX"
}

cleanup_sandbox() {
  if [ -n "$SANDBOX" ] && [ -d "$SANDBOX" ]; then
    rm -rf "$SANDBOX"
  fi
  SANDBOX=""
  export PATH="$ORIG_PATH"
  if [ -n "$ORIG_HOME" ]; then export HOME="$ORIG_HOME"; fi
  if [ -n "$ORIG_CLAUDE_CONFIG_DIR" ]; then
    export CLAUDE_CONFIG_DIR="$ORIG_CLAUDE_CONFIG_DIR"
  else
    unset CLAUDE_CONFIG_DIR
  fi
  unset _NAZCA_FEEDBACK_HOOK_RUNNING FEEDBACK_HOOK_DRYRUN FEEDBACK_HOOK_NO_SUMMARY
}

stub_claude() {
  export PATH="$STUBS_DIR:$PATH"
}

# fire_hook <hook_basename> <transcript_path> [extra args for hook]
# Pipes a JSON payload (session_id + transcript_path) into the hook in DRYRUN mode.
# Captures stdout (the dry-run payload) and returns the hook's exit code.
fire_hook() {
  local hook_name="$1"
  local transcript_path="$2"
  shift 2
  local session_id="${SESSION_ID_OVERRIDE:-test-session-$$}"
  local input
  input=$(jq -n \
    --arg sid "$session_id" \
    --arg tp "$transcript_path" \
    '{session_id: $sid, transcript_path: $tp}')
  FEEDBACK_HOOK_DRYRUN=1 FEEDBACK_HOOK_NO_SUMMARY=1 \
    bash "$HOOKS_DIR/$hook_name" "$@" <<< "$input"
}

# Like fire_hook, but lets the stubbed `claude` produce a real summary
# (FEEDBACK_HOOK_NO_SUMMARY is intentionally NOT set).
fire_hook_with_summary() {
  local hook_name="$1"
  local transcript_path="$2"
  shift 2
  local session_id="${SESSION_ID_OVERRIDE:-test-session-$$}"
  local input
  input=$(jq -n \
    --arg sid "$session_id" \
    --arg tp "$transcript_path" \
    '{session_id: $sid, transcript_path: $tp}')
  FEEDBACK_HOOK_DRYRUN=1 \
    bash "$HOOKS_DIR/$hook_name" "$@" <<< "$input"
}

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    return 0
  fi
  echo "    FAIL: $name"
  echo "      expected: $expected"
  echo "      actual:   $actual"
  return 1
}

assert_contains() {
  local name="$1" haystack="$2" needle="$3"
  case "$haystack" in
    *"$needle"*) return 0 ;;
  esac
  echo "    FAIL: $name"
  echo "      needle not found: $needle"
  echo "      haystack (first 400 chars): ${haystack:0:400}"
  return 1
}

assert_not_contains() {
  local name="$1" haystack="$2" needle="$3"
  case "$haystack" in
    *"$needle"*)
      echo "    FAIL: $name"
      echo "      should not contain: $needle"
      echo "      haystack (first 400 chars): ${haystack:0:400}"
      return 1
      ;;
  esac
  return 0
}

# assert_jq_path <name> <json> <jq filter> <expected>
assert_jq_path() {
  local name="$1" json="$2" filter="$3" expected="$4"
  local actual
  actual=$(printf '%s' "$json" | jq -r "$filter" 2>/dev/null)
  if [ "$expected" = "$actual" ]; then
    return 0
  fi
  echo "    FAIL: $name"
  echo "      jq filter: $filter"
  echo "      expected:  $expected"
  echo "      actual:    $actual"
  return 1
}

assert_not_empty() {
  local name="$1" value="$2"
  if [ -n "$value" ]; then return 0; fi
  echo "    FAIL: $name (value was empty)"
  return 1
}

assert_empty() {
  local name="$1" value="$2"
  if [ -z "$value" ]; then return 0; fi
  echo "    FAIL: $name"
  echo "      expected empty, got: ${value:0:200}"
  return 1
}

# Pre-populate the cumulative state file for cross-session tests.
# Usage: seed_state "$USER" cumulative_turns last_checkpoint_at last_stop_at
seed_state() {
  local user="$1" cum="$2" lcp="$3" lsa="$4"
  local file="$CLAUDE_CONFIG_DIR/state/feedback-checkpoint.json"
  jq -n \
    --arg u "$user" \
    --argjson cum "$cum" \
    --argjson lcp "$lcp" \
    --argjson lsa "$lsa" \
    '{($u): {cumulative_turns: $cum, last_checkpoint_at: $lcp, last_stop_at: $lsa, session_seen: {}, updated_at: ""}}' \
    > "$file"
}

read_state_field() {
  local user="$1" field="$2"
  local file="$CLAUDE_CONFIG_DIR/state/feedback-checkpoint.json"
  if [ ! -r "$file" ]; then echo ""; return; fi
  jq -r --arg u "$user" --arg f "$field" '.[$u][$f] // ""' "$file" 2>/dev/null
}
