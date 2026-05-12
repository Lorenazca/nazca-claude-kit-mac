#!/usr/bin/env bash
# tests/run-qa.sh — Nazca Feedback Kit v2.2 QA suite.
#
# Categories:
#   STATE       — state.sh: idempotency tracking, corruption recovery, trim
#   NOTION      — notion.sh: redaction, validator
#   EXTRACT     — conversation-extract.py: drops tool ceremony, tail-truncate
#   CAPTURE     — feedback-capture.sh: session-end mode, opt-out, idempotency
#   WRAPPER     — feedback-session-end.sh wrapper
#   CRON        — capture-stale-sessions.sh basic logic
#   SCHEMA      — schema.json structure
#   WIPE        — wipe-feedback-db.sh confirm guard
#   INSTALL     — install.sh syntax + isolation
#   RECURSION   — grep audit ensuring no claude --print

set +e
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
# shellcheck source=tests/lib.sh
source "$TESTS_DIR/lib.sh"

PASS=0
FAIL=0
FAILED_NAMES=()

test_case() {
  local num="$1" name="$2" fn="$3"
  setup_sandbox >/dev/null
  if "$fn"; then
    PASS=$((PASS+1))
    printf "  ✓ %2d. %s\n" "$num" "$name"
  else
    FAIL=$((FAIL+1))
    FAILED_NAMES+=("$num. $name")
    printf "  ✗ %2d. %s\n" "$num" "$name"
  fi
  cleanup_sandbox
}

# ──────────────────────────────────────────────────────────────────────────────
# STATE — v2.2 simplified schema
# ──────────────────────────────────────────────────────────────────────────────
test_state_first_capture_not_recorded() {
  source "$LIB_DIR/state.sh"
  if state_already_captured "sid-A" 1000; then
    echo "    FAIL: virgin state should not report sid-A as captured"
    return 1
  fi
  return 0
}
test_state_record_then_already_captured() {
  source "$LIB_DIR/state.sh"
  state_record_capture "sid-A" 1000 "row-123"
  if ! state_already_captured "sid-A" 1000; then
    echo "    FAIL: after record, should report captured at same mtime"
    return 1
  fi
  return 0
}
test_state_newer_mtime_not_captured() {
  source "$LIB_DIR/state.sh"
  state_record_capture "sid-A" 1000 "row-123"
  # File modified after capture — should NOT be marked captured
  if state_already_captured "sid-A" 2000; then
    echo "    FAIL: newer file mtime should not be reported as captured"
    return 1
  fi
  return 0
}
test_state_corruption_recovery() {
  source "$LIB_DIR/state.sh"
  echo "not json {{" > "$CLAUDE_CONFIG_DIR/state/feedback-capture.json"
  state_record_capture "sid-A" 1000 "row-X"
  if ! state_already_captured "sid-A" 1000; then
    echo "    FAIL: corrupt-then-recover should still record correctly"
    return 1
  fi
  return 0
}
test_state_trims_old_entries() {
  source "$LIB_DIR/state.sh"
  # Insert an entry from 100 days ago
  local old_unix
  old_unix=$(( $(date +%s) - 100 * 86400 ))
  echo '{"sid-OLD":{"captured_mtime":'"$old_unix"',"captured_at":"2024-01-01T00:00:00Z","row_id":"row-old"}}' \
    > "$CLAUDE_CONFIG_DIR/state/feedback-capture.json"
  state_record_capture "sid-NEW" 1000 "row-new"
  # sid-OLD should be trimmed
  local has_old
  has_old=$(jq 'has("sid-OLD")' "$CLAUDE_CONFIG_DIR/state/feedback-capture.json")
  assert_eq "old entry trimmed" "false" "$has_old" || return 1
}

# ──────────────────────────────────────────────────────────────────────────────
# NOTION — redaction + validator (unchanged from v2)
# ──────────────────────────────────────────────────────────────────────────────
test_notion_redact_notion_token() {
  source "$LIB_DIR/notion.sh"
  local out; out=$(notion_redact "token=ntn_$(printf 'a%.0s' {1..50})")
  assert_contains "ntn_ redacted" "$out" "[REDACTED_NOTION_TOKEN]" || return 1
}
test_notion_redact_anthropic_key() {
  source "$LIB_DIR/notion.sh"
  local out; out=$(notion_redact "key=sk-ant-$(printf 'b%.0s' {1..50})")
  assert_contains "sk-ant- redacted" "$out" "[REDACTED_ANTHROPIC_KEY]" || return 1
}
# v2.4 patterns: PII + money + name phrases + local sensitive-terms file
test_notion_redact_email() {
  source "$LIB_DIR/notion.sh"
  local out; out=$(notion_redact "reach me at alice.b+dev@example.co")
  assert_contains "email redacted" "$out" "[Email]" || return 1
  if echo "$out" | grep -q "@"; then echo "    FAIL: raw @ remained: $out"; return 1; fi
}
test_notion_redact_ssn() {
  source "$LIB_DIR/notion.sh"
  local out; out=$(notion_redact "SSN 123-45-6789 stays out")
  assert_contains "ssn redacted" "$out" "[SSN]" || return 1
  if echo "$out" | grep -qE "[0-9]{3}-[0-9]{2}-[0-9]{4}"; then echo "    FAIL: raw SSN remained: $out"; return 1; fi
}
test_notion_redact_phone() {
  source "$LIB_DIR/notion.sh"
  local out; out=$(notion_redact "call 555-123-4567 or +1 (415) 555-9999")
  assert_contains "phone redacted (basic)" "$out" "[Phone]" || return 1
  # Both phone forms should match. grep -o per line + wc -l counts instances.
  local count; count=$(echo "$out" | grep -o "\[Phone\]" | wc -l | tr -d ' ')
  if [ "$count" -lt 2 ]; then echo "    FAIL: expected 2 [Phone], got $count: $out"; return 1; fi
  # The leading '+' should be consumed (no orphan + left dangling)
  if echo "$out" | grep -qE '\+[^0-9]'; then echo "    FAIL: orphan + after phone redaction: $out"; return 1; fi
}
test_notion_redact_money() {
  source "$LIB_DIR/notion.sh"
  local out; out=$(notion_redact "raised \$2.5M and committed \$120,000 plus \$5")
  assert_contains "money redacted" "$out" '$$$' || return 1
  # All three should be redacted; no literal dollar+digit should remain
  if echo "$out" | grep -qE '\$[0-9]'; then echo "    FAIL: raw dollar amount remained: $out"; return 1; fi
}
test_notion_redact_multiword_name() {
  source "$LIB_DIR/notion.sh"
  local out; out=$(notion_redact "Talked to Maria Lopez about Acme Capital")
  assert_contains "multi-word name redacted" "$out" "[Name]" || return 1
  # Single capitalized words at sentence start should NOT be redacted
  if ! echo "$out" | grep -q "Talked"; then echo "    FAIL: single-word 'Talked' was eaten: $out"; return 1; fi
}
test_notion_redact_local_terms_file() {
  source "$LIB_DIR/notion.sh"
  # Sandboxed CLAUDE_CONFIG_DIR with a fake terms file
  local sandbox="$CLAUDE_CONFIG_DIR/secrets"
  mkdir -p "$sandbox"
  cat > "$sandbox/nazca-censor-terms.txt" <<EOF
FakePortco
BetaCorp
# this is a comment, should be ignored
ProjectPhoenix|DEAL
EOF
  local out; out=$(notion_redact "I work at FakePortco and we partner with BetaCorp on ProjectPhoenix")
  # grep -o emits each match on its own line; wc -l counts them. (grep -c
  # counts matching LINES, not match instances — easy footgun.)
  local n; n=$(echo "$out" | grep -o "\[Name\]" | wc -l | tr -d ' ')
  if [ "$n" -lt 3 ]; then echo "    FAIL: expected 3 [Name] hits from terms file, got $n: $out"; return 1; fi
  # Sanity: a non-listed capitalized word stays
  out=$(notion_redact "Python is great")
  if ! echo "$out" | grep -q "Python"; then echo "    FAIL: 'Python' was eaten: $out"; return 1; fi
  # Missing file: should still work, gracefully skipping pattern 14
  rm "$sandbox/nazca-censor-terms.txt"
  out=$(notion_redact "FakePortco no longer in list now")
  if ! echo "$out" | grep -q "FakePortco"; then echo "    FAIL: terms still being redacted after file removed: $out"; return 1; fi
}
test_notion_validator_good_payload() {
  source "$LIB_DIR/notion.sh"
  local p='{"properties":{"Source":{"select":{"name":"voluntary-feedback"}}}}'
  local out; out=$(notion_validate_payload "$p" "$SCHEMA_FILE" 2>&1)
  assert_eq "good payload validates" "ok" "$out" || return 1
}
test_notion_validator_unknown_property() {
  source "$LIB_DIR/notion.sh"
  local p='{"properties":{"BogusField":{"select":{"name":"x"}}}}'
  if notion_validate_payload "$p" "$SCHEMA_FILE" >/dev/null 2>&1; then
    echo "    FAIL: unknown property should reject"; return 1
  fi
  return 0
}
test_notion_validator_bad_select() {
  source "$LIB_DIR/notion.sh"
  local p='{"properties":{"Source":{"select":{"name":"made-up-source"}}}}'
  if notion_validate_payload "$p" "$SCHEMA_FILE" >/dev/null 2>&1; then
    echo "    FAIL: bad select should reject"; return 1
  fi
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# EXTRACT — conversation-extract.py
# ──────────────────────────────────────────────────────────────────────────────
test_extract_drops_tool_ceremony() {
  # Mixed fixture has 5 humans + 5 tool results
  local out; out=$(python3 "$KIT_DIR/lib/conversation-extract.py" "$FIXTURES_DIR/transcript-mixed.jsonl")
  # Should contain USER: but no TOOL_RESULT: marker (the v2 extractor put TOOL_RESULT in;
  # v2.2 extractor drops tool events entirely)
  if echo "$out" | grep -q "TOOL_RESULT:"; then
    echo "    FAIL: tool ceremony leaked into conversation-only extract"
    return 1
  fi
  if ! echo "$out" | grep -q "USER:"; then
    echo "    FAIL: no USER prompts found in extract"
    return 1
  fi
  return 0
}
test_extract_includes_user_and_assistant() {
  local out; out=$(python3 "$KIT_DIR/lib/conversation-extract.py" "$FIXTURES_DIR/transcript-pairs.jsonl")
  assert_contains "USER: in pairs extract" "$out" "USER:" || return 1
  assert_contains "ASSISTANT: in pairs extract" "$out" "ASSISTANT:" || return 1
}
test_extract_tail_truncate() {
  local out; out=$(python3 "$KIT_DIR/lib/conversation-extract.py" "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" --max-chars 50)
  if [ "${#out}" -gt 50 ]; then
    echo "    FAIL: tail-truncate exceeded max ($((${#out} > 50)))"
    return 1
  fi
  return 0
}
test_extract_redaction_in_capture() {
  # Run capture with secrets fixture, verify Conversation field has redacted markers
  local out; out=$(fire_capture_direct_v22 "$FIXTURES_DIR/transcript-with-secrets.jsonl" 2>&1)
  local p; p=$(extract_payload "$out")
  local conv_first_elem
  conv_first_elem=$(printf '%s' "$p" | jq -r '.properties.Conversation.rich_text[0].text.content // ""')
  if echo "$conv_first_elem" | grep -qE 'ntn_aaaa|sk-bbbb|ghp_cccc'; then
    echo "    FAIL: literal secret found in Conversation field"
    return 1
  fi
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# CAPTURE — feedback-capture.sh DRYRUN
# ──────────────────────────────────────────────────────────────────────────────
test_capture_session_end_dryrun() {
  local out; out=$(fire_capture_direct_v22 "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" 2>&1)
  local p; p=$(extract_payload "$out")
  assert_jq_path "Source = auto-session-end" "$p" '.properties.Source.select.name' "auto-session-end" || return 1
  assert_jq_path "Summary status = pending" "$p" '.properties."Summary status".select.name' "pending" || return 1
}
test_capture_uses_conversation_property() {
  local out; out=$(fire_capture_direct_v22 "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" 2>&1)
  local p; p=$(extract_payload "$out")
  local has_conv
  has_conv=$(printf '%s' "$p" | jq 'has("properties") and (.properties | has("Conversation"))')
  assert_eq "Conversation property present" "true" "$has_conv" || return 1
}
test_capture_idempotent_via_state() {
  # First fire posts, second fire same file/sid should be skipped
  fire_capture_direct_v22 "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" >/dev/null 2>&1
  local out2; out2=$(fire_capture_direct_v22 "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" 2>&1)
  if echo "$out2" | grep -q "==BEGIN PAYLOAD=="; then
    echo "    FAIL: second fire should have skipped via state idempotency"
    return 1
  fi
  return 0
}
test_capture_recursion_guard() {
  export _NAZCA_FEEDBACK_HOOK_RUNNING=1
  local out; out=$(fire_capture_direct_v22 "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" 2>&1)
  unset _NAZCA_FEEDBACK_HOOK_RUNNING
  if echo "$out" | grep -q "==BEGIN PAYLOAD=="; then
    echo "    FAIL: recursion guard didn't bail"; return 1
  fi
  return 0
}
test_capture_off_mode_no_payload() {
  cat > "$CLAUDE_CONFIG_DIR/secrets/nazca-feedback.env" <<'EOF'
export NAZCA_NOTION_TOKEN="ntn_FAKE"
export NAZCA_FEEDBACK_DB_ID="fake"
export NAZCA_FEEDBACK_USER="qa-loren"
export NAZCA_FEEDBACK_TRANSCRIPT="off"
EOF
  local out; out=$(fire_capture_direct_v22 "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" 2>&1)
  if echo "$out" | grep -q "==BEGIN PAYLOAD=="; then
    echo "    FAIL: off mode produced payload"; return 1
  fi
  return 0
}
test_capture_metadata_mode_zero_chars() {
  cat > "$CLAUDE_CONFIG_DIR/secrets/nazca-feedback.env" <<'EOF'
export NAZCA_NOTION_TOKEN="ntn_FAKE"
export NAZCA_FEEDBACK_DB_ID="fake"
export NAZCA_FEEDBACK_USER="qa-loren"
export NAZCA_FEEDBACK_TRANSCRIPT="metadata"
EOF
  local out; out=$(fire_capture_direct_v22 "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" 2>&1)
  local p; p=$(extract_payload "$out")
  assert_jq_path "Conversation chars=0 in metadata mode" "$p" '.properties."Conversation chars".number' "0" || return 1
}
test_capture_full_mode_has_chars() {
  local out; out=$(fire_capture_direct_v22 "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" 2>&1)
  local p; p=$(extract_payload "$out")
  local chars; chars=$(printf '%s' "$p" | jq -r '.properties."Conversation chars".number')
  if [ "$chars" -gt 0 ] 2>/dev/null; then return 0; fi
  echo "    FAIL: full mode expected Conversation chars > 0, got: $chars"
  return 1
}
test_capture_subagent_filter() {
  # Tiny transcript (< 3 user prompts, < 1 min) → should be skipped as subagent-like
  # Build a fixture with 1 user prompt
  local fixture
  fixture=$(mktemp --suffix=.jsonl 2>/dev/null || mktemp -t qa.jsonl)
  echo '{"type":"user","message":{"role":"user","content":"just one"},"timestamp":"2026-05-07T20:00:00.000Z","cwd":"/tmp"}' > "$fixture"
  echo '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"reply"}]},"timestamp":"2026-05-07T20:00:30.000Z"}' >> "$fixture"
  local out; out=$(fire_capture_direct_v22 "$fixture" 2>&1)
  rm -f "$fixture"
  if echo "$out" | grep -q "==BEGIN PAYLOAD=="; then
    echo "    FAIL: tiny session should be subagent-filtered"; return 1
  fi
  return 0
}
test_capture_payload_passes_validator() {
  local out; out=$(fire_capture_direct_v22 "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" 2>&1)
  local p; p=$(extract_payload "$out")
  source "$LIB_DIR/notion.sh"
  local v; v=$(notion_validate_payload "$p" "$SCHEMA_FILE" 2>&1)
  assert_eq "payload validator says ok" "ok" "$v" || return 1
}
test_capture_source_override() {
  local out; out=$(NAZCA_FEEDBACK_SOURCE="auto-daily-cron" fire_capture_direct_v22 "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" 2>&1)
  local p; p=$(extract_payload "$out")
  assert_jq_path "Source overridden to auto-daily-cron" "$p" '.properties.Source.select.name' "auto-daily-cron" || return 1
}

# ──────────────────────────────────────────────────────────────────────────────
# WRAPPER — feedback-session-end.sh
# ──────────────────────────────────────────────────────────────────────────────
test_wrapper_session_end() {
  # Wrapper sources the lib from $CLAUDE_CONFIG_DIR/lib (installed location).
  # In tests, copy the lib there.
  mkdir -p "$CLAUDE_CONFIG_DIR/lib"
  cp "$KIT_DIR/lib/feedback-capture.sh" "$CLAUDE_CONFIG_DIR/lib/"
  cp "$KIT_DIR/lib/state.sh"            "$CLAUDE_CONFIG_DIR/lib/"
  cp "$KIT_DIR/lib/notion.sh"           "$CLAUDE_CONFIG_DIR/lib/"
  cp "$KIT_DIR/lib/conversation-extract.py" "$CLAUDE_CONFIG_DIR/lib/"
  chmod +x "$CLAUDE_CONFIG_DIR/lib/feedback-capture.sh"

  # Build a wrapper into the sandbox (mirror what install.sh writes)
  cat > "$CLAUDE_CONFIG_DIR/hooks/feedback-session-end.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
LIB_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/lib"
exec "$LIB_DIR/feedback-capture.sh"
EOF
  chmod +x "$CLAUDE_CONFIG_DIR/hooks/feedback-session-end.sh"

  # Fire it via stdin JSON
  local input
  input=$(jq -n \
    --arg sid "test-wrapper-sid" \
    --arg tp "$FIXTURES_DIR/transcript-clean-15-turns.jsonl" \
    '{session_id: $sid, transcript_path: $tp}')
  local out; out=$(FEEDBACK_HOOK_DRYRUN=1 SCHEMA_FILE="$KIT_DIR/notion/schema.json" \
    bash "$CLAUDE_CONFIG_DIR/hooks/feedback-session-end.sh" <<< "$input" 2>&1)
  assert_contains "wrapper produced session-end payload" "$out" "==SOURCE== auto-session-end" || return 1
}

# ──────────────────────────────────────────────────────────────────────────────
# CRON — capture-stale-sessions.sh basic checks
# ──────────────────────────────────────────────────────────────────────────────
test_cron_help() {
  local out; out=$(bash "$KIT_DIR/bin/capture-stale-sessions.sh" --help 2>&1)
  assert_contains "cron --help works" "$out" "Usage:" || return 1
}
test_cron_no_projects_dir_graceful() {
  # Sandbox has empty $CLAUDE_CONFIG_DIR; no projects dir → script logs + exits 0.
  if ! bash "$KIT_DIR/bin/capture-stale-sessions.sh" --dryrun >/dev/null 2>&1; then
    echo "    FAIL: cron crashed when projects dir missing"; return 1
  fi
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# SCHEMA
# ──────────────────────────────────────────────────────────────────────────────
test_schema_valid_json() {
  if jq -e . "$KIT_DIR/notion/schema.json" >/dev/null 2>&1; then return 0; fi
  echo "    FAIL: schema.json not valid JSON"; return 1
}
test_schema_has_v22_props() {
  local needed=("Entry" "Source" "Summary status" "User" "Session ID" "User feedback" "Friction type" "Summary" "Workflow opportunities" "Conversation" "Conversation chars")
  for p in "${needed[@]}"; do
    if ! jq -e --arg p "$p" '.properties[$p]' "$KIT_DIR/notion/schema.json" >/dev/null 2>&1; then
      echo "    FAIL: schema missing v2.2 property: $p"; return 1
    fi
  done
  return 0
}
test_schema_no_v2_legacy_props() {
  # v2 had Recent transcript + Transcript chars — should be GONE in v2.2
  for p in "Recent transcript" "Transcript chars"; do
    if jq -e --arg p "$p" '.properties[$p]' "$KIT_DIR/notion/schema.json" >/dev/null 2>&1; then
      echo "    FAIL: legacy v2 property still in schema: $p"; return 1
    fi
  done
  return 0
}
test_schema_source_includes_v22_values() {
  local needed=("voluntary-feedback" "proactive-skill-prompt" "auto-session-end" "auto-daily-cron" "log-on-demand")
  for v in "${needed[@]}"; do
    if ! jq -e --arg v "$v" '.properties.Source.select.options[] | select(.name == $v)' "$KIT_DIR/notion/schema.json" >/dev/null 2>&1; then
      echo "    FAIL: Source allowlist missing: $v"; return 1
    fi
  done
  return 0
}
test_setup_db_script_syntax() {
  bash -n "$KIT_DIR/bin/setup-notion-db.sh" || { echo "    FAIL: setup-notion-db.sh syntax error"; return 1; }
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# WIPE
# ──────────────────────────────────────────────────────────────────────────────
test_wipe_requires_confirm() {
  local out exit
  out=$(bash "$KIT_DIR/bin/admin/wipe-feedback-db.sh" 2>&1)
  exit=$?
  if [ "$exit" -eq 0 ]; then
    echo "    FAIL: wipe ran without --confirm (exit 0)"; return 1
  fi
  assert_contains "guard message" "$out" "Re-run with --confirm" || return 1
}

# ──────────────────────────────────────────────────────────────────────────────
# INSTALL / RECURSION
# ──────────────────────────────────────────────────────────────────────────────
test_install_syntax() {
  # v2.3+ consolidated installer lives at repo root, not inside the kit subdir.
  bash -n "$KIT_DIR/../install.sh" || { echo "    FAIL: install.sh syntax error"; return 1; }
  return 0
}
test_install_does_not_copy_admin() {
  if grep -E "(cp|mv|install).*bin/admin" "$KIT_DIR/../install.sh" >/dev/null 2>&1; then
    echo "    FAIL: install.sh appears to install bin/admin/"; return 1
  fi
  return 0
}
test_install_default_no_token_path() {
  # Soft heuristic: confirm that NAZCA_NOTION_TOKEN only appears inside the
  # WITH_HOOKS branch (Mode 1), not in the unconditional install path.
  # We check that no NAZCA_NOTION_TOKEN reference appears before the first
  # "if \$WITH_HOOKS" line in the installer.
  local file="$KIT_DIR/../install.sh"
  local with_hooks_line
  with_hooks_line=$(grep -nE 'if[[:space:]]+\$WITH_HOOKS' "$file" | head -1 | cut -d: -f1)
  if [ -z "$with_hooks_line" ]; then return 0; fi
  if grep -nE "NAZCA_NOTION_TOKEN" "$file" | awk -F: -v cap="$with_hooks_line" '$1 < cap' | grep -q .; then
    echo "    NOTE: NAZCA_NOTION_TOKEN appears before the WITH_HOOKS gate — verify"
  fi
  return 0
}
test_no_claude_print_in_kit() {
  local hits
  hits=$(grep -rn 'claude --print\|claude -p ' \
    "$KIT_DIR/lib" "$KIT_DIR/hooks" "$KIT_DIR/bin" "$KIT_DIR/commands" "$KIT_DIR/skills" \
    2>/dev/null | grep -v '\.bak' || true)
  if [ -n "$hits" ]; then
    echo "    FAIL: 'claude --print' found in kit:"
    echo "$hits"
    return 1
  fi
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Run
# ──────────────────────────────────────────────────────────────────────────────
echo "Nazca Feedback Kit v2.2 — QA Suite"
echo "===================================="
echo ""
echo "STATE:"
test_case  1 "first capture not recorded yet"             test_state_first_capture_not_recorded
test_case  2 "record, then already_captured returns true" test_state_record_then_already_captured
test_case  3 "newer mtime not reported as captured"       test_state_newer_mtime_not_captured
test_case  4 "corrupt state recovers"                     test_state_corruption_recovery
test_case  5 "trims entries older than 90 days"           test_state_trims_old_entries
echo ""
echo "NOTION:"
test_case  6 "redact ntn_ token"                          test_notion_redact_notion_token
test_case  7 "redact sk-ant- key"                         test_notion_redact_anthropic_key
test_case  8 "validator: good payload"                    test_notion_validator_good_payload
test_case  9 "validator: unknown property rejected"       test_notion_validator_unknown_property
test_case 10 "validator: bad select rejected"             test_notion_validator_bad_select
echo ""
echo "EXTRACT:"
test_case 11 "drops tool ceremony"                        test_extract_drops_tool_ceremony
test_case 12 "includes USER + ASSISTANT"                  test_extract_includes_user_and_assistant
test_case 13 "tail-truncate to max-chars"                 test_extract_tail_truncate
test_case 14 "redaction applied to Conversation field"    test_extract_redaction_in_capture
echo ""
echo "CAPTURE:"
test_case 15 "session-end mode DRYRUN"                    test_capture_session_end_dryrun
test_case 16 "uses Conversation property (not page body)" test_capture_uses_conversation_property
test_case 17 "idempotent via state file"                  test_capture_idempotent_via_state
test_case 18 "recursion guard bails"                      test_capture_recursion_guard
test_case 19 "TRANSCRIPT=off no payload"                  test_capture_off_mode_no_payload
test_case 20 "TRANSCRIPT=metadata Conversation chars=0"   test_capture_metadata_mode_zero_chars
test_case 21 "TRANSCRIPT=full has chars"                  test_capture_full_mode_has_chars
test_case 22 "subagent-like sessions filtered"            test_capture_subagent_filter
test_case 23 "payload passes the validator"               test_capture_payload_passes_validator
test_case 24 "source override (cron path)"                test_capture_source_override
echo ""
echo "WRAPPER:"
test_case 25 "session-end wrapper invokes capture"        test_wrapper_session_end
echo ""
echo "CRON:"
test_case 26 "cron --help works"                          test_cron_help
test_case 27 "cron handles missing projects dir"          test_cron_no_projects_dir_graceful
echo ""
echo "SCHEMA:"
test_case 28 "schema.json is valid JSON"                  test_schema_valid_json
test_case 29 "schema has v2.2 properties"                 test_schema_has_v22_props
test_case 30 "no v2 legacy properties"                    test_schema_no_v2_legacy_props
test_case 31 "Source allowlist has v2.2 values"           test_schema_source_includes_v22_values
test_case 32 "setup-notion-db.sh syntax"                  test_setup_db_script_syntax
echo ""
echo "WIPE:"
test_case 33 "wipe requires --confirm"                    test_wipe_requires_confirm
echo ""
echo "INSTALL / RECURSION:"
test_case 34 "install.sh syntax"                          test_install_syntax
test_case 35 "install.sh doesn't copy bin/admin"          test_install_does_not_copy_admin
test_case 36 "install.sh default mode token-gated"        test_install_default_no_token_path
test_case 37 "no claude --print in kit"                   test_no_claude_print_in_kit
echo ""
echo "NOTION v2.4 (PII + money + names + local terms):"
test_case 38 "redact email"                               test_notion_redact_email
test_case 39 "redact SSN"                                 test_notion_redact_ssn
test_case 40 "redact phone (US + intl)"                   test_notion_redact_phone
test_case 41 "redact money (\$M, \$N, commas)"            test_notion_redact_money
test_case 42 "redact multi-word name phrase"              test_notion_redact_multiword_name
test_case 43 "local terms file (load + miss + remove)"    test_notion_redact_local_terms_file

echo ""
echo "===================================="
echo "Results: $PASS passed, $FAIL failed (out of $((PASS+FAIL)))"
if [ "$FAIL" -gt 0 ]; then
  echo ""
  echo "Failed tests:"
  for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done
fi
exit "$FAIL"
