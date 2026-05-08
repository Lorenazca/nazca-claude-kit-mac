#!/usr/bin/env bash
# tests/lib.sh — shared helpers for the Nazca Feedback Kit v2 QA suite.
#
# Each test runs in a per-test sandbox: HOME=$SANDBOX,
# CLAUDE_CONFIG_DIR=$SANDBOX/.claude. Hooks fire under FEEDBACK_HOOK_DRYRUN=1
# so the payload is printed to stdout instead of POSTing to Notion.

# shellcheck disable=SC2034  # vars are read by sourcing scripts
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
HOOKS_DIR="$KIT_DIR/hooks"
LIB_DIR="$KIT_DIR/lib"
BIN_DIR="$KIT_DIR/bin"
FIXTURES_DIR="$TESTS_DIR/fixtures"
STUBS_DIR="$TESTS_DIR/stubs"
SCHEMA_FILE="$KIT_DIR/notion/schema.json"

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
export NAZCA_FEEDBACK_USER="qa-loren"
export NAZCA_FEEDBACK_TRANSCRIPT="full"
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
  unset _NAZCA_FEEDBACK_HOOK_RUNNING FEEDBACK_HOOK_DRYRUN
}

# fire_wrapper <wrapper_basename> <transcript_path>
# Wrappers are checkpoint, long-session, session-end. Pipes JSON stdin in DRYRUN.
fire_wrapper() {
  local hook_name="$1"
  local transcript_path="$2"
  local session_id="${SESSION_ID_OVERRIDE:-test-session-$$}"
  local input
  input=$(jq -n \
    --arg sid "$session_id" \
    --arg tp "$transcript_path" \
    '{session_id: $sid, transcript_path: $tp}')
  FEEDBACK_HOOK_DRYRUN=1 \
    bash "$HOOKS_DIR/$hook_name" <<< "$input"
}

# fire_capture_direct <mode> <transcript_path> — v2 helper, kept for legacy tests.
# Bypasses wrapper, calls lib with --mode arg.
fire_capture_direct() {
  local mode="$1"
  local transcript_path="$2"
  local session_id="${SESSION_ID_OVERRIDE:-test-session-$$}"
  local input
  input=$(jq -n \
    --arg sid "$session_id" \
    --arg tp "$transcript_path" \
    '{session_id: $sid, transcript_path: $tp}')
  FEEDBACK_HOOK_DRYRUN=1 \
    bash "$LIB_DIR/feedback-capture.sh" --mode="$mode" <<< "$input"
}

# fire_capture_direct_v22 <transcript_path> — v2.2 helper.
# v2.2's lib takes a transcript path as $1 directly (no --mode arg).
# stdin is also supported but $1 takes precedence.
fire_capture_direct_v22() {
  local transcript_path="$1"
  local session_id="${SESSION_ID_OVERRIDE:-test-session-$$}"
  local input
  input=$(jq -n \
    --arg sid "$session_id" \
    --arg tp "$transcript_path" \
    '{session_id: $sid, transcript_path: $tp}')
  FEEDBACK_HOOK_DRYRUN=1 SCHEMA_FILE="$KIT_DIR/notion/schema.json" \
    bash "$LIB_DIR/feedback-capture.sh" "$transcript_path" <<< "$input"
}

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then return 0; fi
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
  if [ "$expected" = "$actual" ]; then return 0; fi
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

# Seed the v2 state file for cross-session tests.
# Usage: seed_state_v2 USER cum_turns last_cp last_long last_session_end_sid
seed_state_v2() {
  local user="$1" cum="$2" lcp="$3" lls="$4" lses="${5:-}"
  local file="$CLAUDE_CONFIG_DIR/state/feedback-capture.json"
  jq -n \
    --arg u "$user" \
    --argjson cum "$cum" \
    --argjson lcp "$lcp" \
    --argjson lls "$lls" \
    --arg lses "$lses" \
    '{($u): {
      cumulative_turns: $cum,
      last_checkpoint_at: $lcp,
      last_long_session_at: $lls,
      last_session_end_sid: $lses,
      session_seen: {},
      updated_at: ""
    }}' > "$file"
}

read_state_field_v2() {
  local user="$1" field="$2"
  local file="$CLAUDE_CONFIG_DIR/state/feedback-capture.json"
  if [ ! -r "$file" ]; then echo ""; return; fi
  jq -r --arg u "$user" --arg f "$field" '.[$u][$f] // ""' "$file" 2>/dev/null
}

# Extract a payload from the DRYRUN output (between BEGIN/END markers).
extract_payload() {
  local out="$1"
  echo "$out" | awk '/^==BEGIN PAYLOAD==$/{flag=1; next} /^==END PAYLOAD==$/{flag=0} flag'
}
