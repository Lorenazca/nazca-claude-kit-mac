#!/usr/bin/env bash
# run-qa.sh — Nazca Feedback Kit QA test runner.
# 18 sandboxed regression tests. No real Notion writes. No real `claude` CLI.
# Run: bash tests/run-qa.sh

set +e  # individual tests handle their own pass/fail; runner must continue
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh disable=SC1091
source "$TESTS_DIR/lib.sh"

# All test_* functions below are invoked indirectly through run_test "$fn".
# Silence shellcheck's "function never invoked" false positive on each.
# shellcheck disable=SC2329

PASS=0
FAIL=0
FAILED_NAMES=()

# Run a single test in its own sandbox. The test function should return 0 on
# pass and non-zero on fail. Stdout from the test is captured and shown only on
# failure (keeps the runner output tidy on green runs).
run_test() {
  local name="$1"
  local fn="$2"
  setup_sandbox >/dev/null
  local out
  out=$("$fn" 2>&1)
  local rc=$?
  if [ $rc -eq 0 ]; then
    PASS=$((PASS + 1))
    printf '  PASS  %s\n' "$name"
  else
    FAIL=$((FAIL + 1))
    FAILED_NAMES+=("$name")
    printf '  FAIL  %s\n' "$name"
    printf '%s\n' "$out" | sed 's/^/        /'
  fi
  cleanup_sandbox
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 1 — recursion guard, env var preset
# Hook should exit 0 with no payload on stdout.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_recursion_guard_set() {
  local tp="$FIXTURES_DIR/transcript-clean-15-turns.jsonl"
  local input
  input=$(jq -n --arg sid "test-recursion" --arg tp "$tp" \
    '{session_id: $sid, transcript_path: $tp}')
  local out
  out=$(_NAZCA_FEEDBACK_HOOK_RUNNING=1 FEEDBACK_HOOK_DRYRUN=1 \
    bash "$HOOKS_DIR/feedback-stop.sh" <<< "$input")
  assert_empty "stop hook stdout when guard set" "$out" || return 1

  out=$(_NAZCA_FEEDBACK_HOOK_RUNNING=1 FEEDBACK_HOOK_DRYRUN=1 \
    bash "$HOOKS_DIR/feedback-checkpoint.sh" <<< "$input")
  assert_empty "checkpoint hook stdout when guard set" "$out" || return 1

  # The stop hook logs the skip; checkpoint hook silently exits.
  assert_contains "stop hook log mentions recursive skip" \
    "$(cat "$CLAUDE_CONFIG_DIR/logs/feedback-hook.log" 2>/dev/null)" \
    "skipping recursive invocation" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 2 — recursion guard not preset; hook runs and exports the var before
# any nested claude invocation.
# We can't observe the export from outside the process easily, but DRYRUN
# guarantees the LLM call is skipped so a successful payload-emitting run
# proves the guard didn't bail. Additionally, we grep the source to confirm
# the export line still exists (regression guard on the hook itself).
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_recursion_guard_unset() {
  local tp="$FIXTURES_DIR/transcript-clean-15-turns.jsonl"
  local out
  out=$(SESSION_ID_OVERRIDE="test-norecur" fire_hook feedback-stop.sh "$tp")

  assert_not_empty "stop hook produced payload" "$out" || return 1
  assert_jq_path "payload has data_source_id" "$out" '.parent.data_source_id' "fake-ds-id" || return 1

  # Hook source must export the guard var before any claude invocation.
  grep -q 'export _NAZCA_FEEDBACK_HOOK_RUNNING=1' "$HOOKS_DIR/feedback-stop.sh" \
    || { echo "    FAIL: feedback-stop.sh missing export of _NAZCA_FEEDBACK_HOOK_RUNNING"; return 1; }
  grep -q 'export _NAZCA_FEEDBACK_HOOK_RUNNING=1' "$HOOKS_DIR/feedback-checkpoint.sh" \
    || { echo "    FAIL: feedback-checkpoint.sh missing export of _NAZCA_FEEDBACK_HOOK_RUNNING"; return 1; }
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 3 — tool-result events filtered out of turn count.
# Mixed fixture has 5 humans + 5 tool-result events. Turn count must be 5
# (stop hook reports raw count; checkpoint reports raw count + 1 in-flight).
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_tool_result_filter() {
  local tp="$FIXTURES_DIR/transcript-mixed.jsonl"
  local out
  out=$(SESSION_ID_OVERRIDE="test-mixed" fire_hook feedback-stop.sh "$tp")
  assert_jq_path "stop hook turn count = 5 (humans only)" "$out" \
    '.properties."Turn count".number' "5" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 4 — paired transcript snippet contains USER:/ASSISTANT: lines and no
# tool_use / thinking blocks.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_transcript_pairs_extracted() {
  local tp="$FIXTURES_DIR/transcript-pairs.jsonl"
  local out
  out=$(SESSION_ID_OVERRIDE="test-pairs" fire_hook feedback-stop.sh "$tp")
  local snippet
  snippet=$(printf '%s' "$out" | jq -r '.properties."Recent transcript".rich_text[0].text.content')

  assert_contains "snippet has USER: line" "$snippet" "USER: question 1" || return 1
  assert_contains "snippet has ASSISTANT: line" "$snippet" "ASSISTANT: response 1" || return 1
  assert_not_contains "snippet has no tool_use" "$snippet" "tool_use" || return 1
  assert_not_contains "snippet has no thinking" "$snippet" "thinking" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 5 — secret redaction for ntn_, sk-, ghp_ patterns.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_secret_redaction() {
  local tp="$FIXTURES_DIR/transcript-with-secrets.jsonl"
  local out
  out=$(SESSION_ID_OVERRIDE="test-secrets" fire_hook feedback-stop.sh "$tp")
  local msgs
  msgs=$(printf '%s' "$out" | jq -r '.properties."Recent user messages".rich_text[0].text.content')

  assert_not_contains "raw notion token redacted" "$msgs" "ntn_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" || return 1
  assert_not_contains "raw anthropic-style token redacted" "$msgs" "sk-bbbbbbbbbbbbbbbbbbbb" || return 1
  assert_not_contains "raw github token redacted" "$msgs" "ghp_cccccccccccccccccccc" || return 1

  assert_contains "redacted notion marker present" "$msgs" "[REDACTED_NOTION_TOKEN]" || return 1
  assert_contains "redacted api-key marker present" "$msgs" "[REDACTED_API_KEY]" || return 1
  assert_contains "redacted github marker present" "$msgs" "[REDACTED_GITHUB_TOKEN]" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 6 — CLAUDE_CONFIG_DIR is honored: hook reads secrets from the sandbox
# tree and writes its log there, NOT to $HOME/.claude.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_claude_config_dir_honored() {
  local tp="$FIXTURES_DIR/transcript-clean-15-turns.jsonl"
  SESSION_ID_OVERRIDE="test-cfgdir" fire_hook feedback-stop.sh "$tp" >/dev/null

  if [ ! -f "$CLAUDE_CONFIG_DIR/logs/feedback-hook.log" ]; then
    echo "    FAIL: hook did not write log to sandbox CLAUDE_CONFIG_DIR"
    return 1
  fi
  # The sandbox's $HOME/.claude IS $CLAUDE_CONFIG_DIR, so verify the hook did
  # NOT create a duplicate at the literal path "$HOME/.claude" (it shouldn't,
  # since CLAUDE_CONFIG_DIR overrides it). Sandbox layout: HOME=$SANDBOX,
  # CLAUDE_CONFIG_DIR=$SANDBOX/.claude — so they're the same in this test.
  # What we really want to verify: nothing leaked outside SANDBOX.
  if [ -d "/tmp/leak-test-claude" ]; then
    echo "    FAIL: hook leaked to /tmp/leak-test-claude"
    return 1
  fi
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 7 — missing transcript file: stop hook should still post a metadata-only
# payload (TURN_COUNT=0, empty messages).
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_missing_transcript() {
  local out
  out=$(SESSION_ID_OVERRIDE="test-notranscript" fire_hook feedback-stop.sh "/nonexistent/file.jsonl")
  assert_not_empty "metadata-only payload emitted" "$out" || return 1
  assert_jq_path "turn count is 0" "$out" '.properties."Turn count".number' "0" || return 1
  assert_jq_path "session id present" "$out" '.properties."Session ID".rich_text[0].text.content' "test-notranscript" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 8 — missing secrets file: hook exits 0 with no payload.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_missing_secrets() {
  rm -f "$CLAUDE_CONFIG_DIR/secrets/nazca-feedback.env"
  local tp="$FIXTURES_DIR/transcript-clean-15-turns.jsonl"
  local out
  out=$(SESSION_ID_OVERRIDE="test-nosecrets" fire_hook feedback-stop.sh "$tp")
  assert_empty "no payload emitted when secrets missing" "$out" || return 1
  out=$(SESSION_ID_OVERRIDE="test-nosecrets" fire_hook feedback-checkpoint.sh "$tp")
  assert_empty "no checkpoint payload when secrets missing" "$out" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 9 — empty token / empty DB ID: hook exits 0 silently.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_empty_token_or_db() {
  cat > "$CLAUDE_CONFIG_DIR/secrets/nazca-feedback.env" <<'EOF'
export NAZCA_NOTION_TOKEN=""
export NAZCA_FEEDBACK_DB_ID=""
EOF
  local tp="$FIXTURES_DIR/transcript-clean-15-turns.jsonl"
  local out
  out=$(SESSION_ID_OVERRIDE="test-emptysecrets" fire_hook feedback-stop.sh "$tp")
  assert_empty "no payload when token/db empty" "$out" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 10 — cumulative checkpoint: first 10 turns.
# Drive the checkpoint hook 10 times in a row from the same session, growing
# the transcript by one human prompt each time. Hook should fire exactly once
# (at turn 10) and stay silent for turns 1-9.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_cumulative_first_10() {
  local tp="$SANDBOX/transcript-grow.jsonl"
  : > "$tp"
  local sid="test-cum-10"
  local fired=0
  for i in $(seq 1 9); do
    local prior=$((i - 1))
    # Append a human prompt for the previous turn (PRIOR_TURNS reflects the
    # transcript BEFORE this prompt; UserPromptSubmit sees prior turns and
    # bumps to current). Start with empty file → on prompt 1, PRIOR_TURNS=0,
    # TURN_COUNT=1.
    if [ "$prior" -ge 1 ]; then
      jq -nc --argjson n "$prior" --arg sid "$sid" \
        --arg ts "2026-04-28T16:$(printf '%02d' "$prior"):00.000Z" \
        '{
          type: "user",
          message: {role: "user", content: ("p" + ($n|tostring))},
          uuid: ("u-" + ($n|tostring)),
          timestamp: $ts,
          cwd: "/Users/test/proj",
          gitBranch: "main",
          sessionId: $sid,
          version: "2.1.117",
          userType: "external"
        }' >> "$tp"
    fi
    local out
    out=$(SESSION_ID_OVERRIDE="$sid" fire_hook feedback-checkpoint.sh "$tp")
    if [ -n "$out" ]; then
      fired=$((fired + 1))
    fi
  done
  assert_eq "no fire in first 9 turns" "0" "$fired" || return 1

  # Now turn 10: append the 9th prior + fire — TURN_COUNT becomes 10
  jq -nc --argjson n 9 --arg sid "$sid" \
    --arg ts "2026-04-28T16:09:30.000Z" \
    '{
      type: "user",
      message: {role: "user", content: "p9"},
      uuid: "u-9",
      timestamp: $ts,
      cwd: "/Users/test/proj",
      gitBranch: "main",
      sessionId: $sid,
      version: "2.1.117",
      userType: "external"
    }' >> "$tp"
  local out
  out=$(SESSION_ID_OVERRIDE="$sid" fire_hook feedback-checkpoint.sh "$tp")
  assert_not_empty "fires at turn 10" "$out" || return 1
  assert_jq_path "turn 10 cumulative" "$out" '.properties."Turn count".number' "10" || return 1

  # State file should reflect last_checkpoint_at = 10
  local lcp
  lcp=$(read_state_field "${USER:-unknown}" last_checkpoint_at)
  assert_eq "state last_checkpoint_at = 10" "10" "$lcp" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 11 — cross-session cumulative.
# Seed state at cumulative=7, last_checkpoint_at=0, with sessionA seen at 7.
# Then a new session B sends a prompt, transcript has 2 prior turns → its
# UserPromptSubmit sees TURN_COUNT=3 from session B alone. Cumulative becomes
# 7+3=10 → fires.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_cumulative_cross_session() {
  local user="${USER:-unknown}"
  # Pre-populate state with prior session A having contributed 7 turns
  jq -n \
    --arg u "$user" \
    '{($u): {
      cumulative_turns: 7,
      last_checkpoint_at: 0,
      last_stop_at: 0,
      session_seen: {"sessionA": 7},
      updated_at: "2026-04-28T15:00:00Z"
    }}' > "$CLAUDE_CONFIG_DIR/state/feedback-checkpoint.json"

  # Build a session B transcript with 2 prior human prompts
  local tp="$SANDBOX/transcript-sessionB.jsonl"
  : > "$tp"
  for i in 1 2; do
    jq -nc --argjson n "$i" \
      --arg ts "2026-04-28T17:$(printf '%02d' "$i"):00.000Z" \
      '{
        type: "user",
        message: {role: "user", content: ("b" + ($n|tostring))},
        uuid: ("ub-" + ($n|tostring)),
        timestamp: $ts,
        cwd: "/Users/test/proj",
        gitBranch: "main",
        sessionId: "sessionB",
        version: "2.1.117",
        userType: "external"
      }' >> "$tp"
  done
  local out
  out=$(SESSION_ID_OVERRIDE="sessionB" fire_hook feedback-checkpoint.sh "$tp")
  assert_not_empty "fires when cumulative crosses 10 in session B" "$out" || return 1
  assert_jq_path "entry shows cumulative turn 10" "$out" '.properties."Turn count".number' "10" || return 1

  local cum
  cum=$(read_state_field "$user" cumulative_turns)
  assert_eq "state cumulative = 10" "10" "$cum" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 12 — same-session idempotency.
# Fire the checkpoint hook twice with the same transcript & session_id at
# turn 11 (one above threshold). The second fire should NOT re-emit (delta=0,
# cumulative unchanged, last_checkpoint_at already advanced).
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_cumulative_idempotency_same_session() {
  local tp="$SANDBOX/transcript-idem.jsonl"
  : > "$tp"
  local sid="sessionIdem"
  # Seed with 10 prior human prompts → next UserPromptSubmit sees TURN_COUNT=11
  for i in $(seq 1 10); do
    jq -nc --argjson n "$i" --arg sid "$sid" \
      --arg ts "2026-04-28T18:$(printf '%02d' "$i"):00.000Z" \
      '{
        type: "user",
        message: {role: "user", content: ("i" + ($n|tostring))},
        uuid: ("ui-" + ($n|tostring)),
        timestamp: $ts,
        cwd: "/Users/test/proj",
        gitBranch: "main",
        sessionId: $sid,
        version: "2.1.117",
        userType: "external"
      }' >> "$tp"
  done
  local out1 out2
  out1=$(SESSION_ID_OVERRIDE="$sid" fire_hook feedback-checkpoint.sh "$tp")
  out2=$(SESSION_ID_OVERRIDE="$sid" fire_hook feedback-checkpoint.sh "$tp")
  assert_not_empty "first fire emits payload" "$out1" || return 1
  assert_empty "second fire does not double-count" "$out2" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 13 — stop hook on SessionEnd (no --max-turns flag): always posts
# regardless of cumulative state.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_stop_session_end_always_posts() {
  local user="${USER:-unknown}"
  # Pre-seed state with last_stop_at very high — irrelevant for SessionEnd path
  seed_state "$user" 999 0 999

  local tp="$FIXTURES_DIR/transcript-clean-15-turns.jsonl"
  local out
  out=$(SESSION_ID_OVERRIDE="test-sessend" fire_hook feedback-stop.sh "$tp")
  assert_not_empty "SessionEnd stop hook posts unconditionally" "$out" || return 1
  assert_jq_path "uses session-end entry style" "$out" \
    '.properties."Entry".title[0].text.content | startswith("Session: ")' "true" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 14 — long-session stop with --max-turns=100, below threshold.
# Seed cumulative=49, last_stop_at=0 — next prompt makes cumulative 50 (49 +
# delta-of-1-from-fresh-session). Hook should NOT post.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_stop_max_turns_below_threshold() {
  local user="${USER:-unknown}"
  seed_state "$user" 49 0 0

  # Empty transcript = TURN_COUNT 0, hook bumps it to 1 internally
  local tp="$SANDBOX/empty.jsonl"
  : > "$tp"
  local out
  out=$(SESSION_ID_OVERRIDE="below-thresh" fire_hook feedback-stop.sh "$tp" --max-turns=100)
  assert_empty "below-threshold long-session does not post" "$out" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 15 — long-session stop with --max-turns=100, at threshold and beyond.
# (a) cumulative reaches 100 → fires once.
# (b) cumulative=110 (next firing 10 above last_stop_at=100, but
#     100 < 100+max → still need 100 from last_stop_at) → no fire.
# (c) cumulative=200 → fires (200-100 >= 100).
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_stop_max_turns_at_and_beyond_threshold() {
  local user="${USER:-unknown}"

  # (a) seed 99 + delta of 1 = cumulative 100
  seed_state "$user" 99 0 0
  local tp="$SANDBOX/empty.jsonl"; : > "$tp"
  local out
  out=$(SESSION_ID_OVERRIDE="at-thresh-a" fire_hook feedback-stop.sh "$tp" --max-turns=100)
  assert_not_empty "fires at cumulative 100" "$out" || return 1
  assert_jq_path "long-session entry title format" "$out" \
    '.properties."Entry".title[0].text.content | startswith("Long-session checkpoint @ cumulative turn ")' "true" || return 1
  local lsa
  lsa=$(read_state_field "$user" last_stop_at)
  assert_eq "last_stop_at advanced to 100" "100" "$lsa" || return 1

  # (b) bump cumulative to 110 — should NOT fire (110-100=10, need 100)
  seed_state "$user" 109 0 100
  out=$(SESSION_ID_OVERRIDE="at-thresh-b" fire_hook feedback-stop.sh "$tp" --max-turns=100)
  assert_empty "no fire at cumulative 110 (last_stop_at=100)" "$out" || return 1

  # (c) bump cumulative to 200 — should fire again
  seed_state "$user" 199 0 100
  out=$(SESSION_ID_OVERRIDE="at-thresh-c" fire_hook feedback-stop.sh "$tp" --max-turns=100)
  assert_not_empty "fires at cumulative 200" "$out" || return 1
  lsa=$(read_state_field "$user" last_stop_at)
  assert_eq "last_stop_at advanced to 200" "200" "$lsa" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 16 — install.sh idempotency: running install twice yields exactly
# one feedback-checkpoint entry on UserPromptSubmit, exactly one
# feedback-stop on SessionEnd, exactly one feedback-stop --max-turns on
# UserPromptSubmit.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_install_idempotency() {
  # Pipe `n` to skip the interactive token prompt — secrets file already exists
  # in the sandbox so install.sh won't re-prompt, but feed empty stdin anyway.
  yes '' | bash "$KIT_DIR/install.sh" --with-hooks >/dev/null 2>&1
  local rc1=$?
  yes '' | bash "$KIT_DIR/install.sh" --with-hooks >/dev/null 2>&1
  local rc2=$?
  assert_eq "first install rc=0" "0" "$rc1" || return 1
  assert_eq "second install rc=0" "0" "$rc2" || return 1

  local settings="$CLAUDE_CONFIG_DIR/settings.json"
  if [ ! -f "$settings" ]; then
    echo "    FAIL: settings.json not created by install"; return 1
  fi

  local cp_count se_count st_count
  cp_count=$(jq '[.hooks.UserPromptSubmit[]?.hooks[]? | select(.command | test("feedback-checkpoint"))] | length' "$settings")
  se_count=$(jq '[.hooks.SessionEnd[]?.hooks[]? | select(.command | test("feedback-stop"))] | length' "$settings")
  st_count=$(jq '[.hooks.UserPromptSubmit[]?.hooks[]? | select(.command | test("feedback-stop"))] | length' "$settings")

  assert_eq "exactly one checkpoint UserPromptSubmit" "1" "$cp_count" || return 1
  assert_eq "exactly one stop SessionEnd" "1" "$se_count" || return 1
  assert_eq "exactly one stop UserPromptSubmit (--max-turns)" "1" "$st_count" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 17 — install.sh migrates a pre-existing Stop event onto SessionEnd.
# Older installs wired feedback-stop to the per-turn `Stop` event (caused 56
# duplicate rows in prod). Re-running install must remove the Stop entry and
# add the SessionEnd entry.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_install_migrates_stop_to_session_end() {
  local settings="$CLAUDE_CONFIG_DIR/settings.json"
  # Pre-populate with the legacy wiring
  jq -n --arg cmd "$CLAUDE_CONFIG_DIR/hooks/feedback-stop.sh" \
    '{
      "hooks": {
        "Stop": [
          {"matcher": "*", "hooks": [{"type":"command","command":$cmd,"async":true}]}
        ]
      }
    }' > "$settings"

  yes '' | bash "$KIT_DIR/install.sh" --with-hooks >/dev/null 2>&1
  local rc=$?
  assert_eq "install rc=0" "0" "$rc" || return 1

  local stop_remaining
  stop_remaining=$(jq '[.hooks.Stop[]?.hooks[]? | select(.command | test("feedback-stop"))] | length' "$settings")
  assert_eq "Stop event no longer wired to feedback-stop" "0" "$stop_remaining" || return 1

  local se_after
  se_after=$(jq '[.hooks.SessionEnd[]?.hooks[]? | select(.command | test("feedback-stop"))] | length' "$settings")
  assert_eq "SessionEnd now has feedback-stop" "1" "$se_after" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Test 18 — payload schema match: all 11 expected properties present with
# the right types matching the live Nazca Notion DB schema.
# ──────────────────────────────────────────────────────────────────────────────
# shellcheck disable=SC2329  # invoked indirectly via run_test
test_payload_schema_match() {
  local tp="$FIXTURES_DIR/transcript-clean-15-turns.jsonl"
  local out
  out=$(SESSION_ID_OVERRIDE="schema-test" fire_hook feedback-stop.sh "$tp")
  assert_not_empty "payload emitted" "$out" || return 1

  # Required properties
  for prop in \
    "Entry" "Source" "User" "Working directory" "Session ID" \
    "Recent user messages" "Recent transcript" "Workflow opportunities" \
    "Turn count" "Session minutes" "Timestamp"; do
    local present
    present=$(printf '%s' "$out" | jq -r --arg p "$prop" '.properties[$p] != null')
    assert_eq "property '$prop' present" "true" "$present" || return 1
  done

  # Type spot-checks
  assert_jq_path "Entry is title type" "$out" '.properties."Entry" | has("title")' "true" || return 1
  assert_jq_path "Source is select type" "$out" '.properties."Source" | has("select")' "true" || return 1
  assert_jq_path "User is rich_text type" "$out" '.properties."User" | has("rich_text")' "true" || return 1
  assert_jq_path "Turn count is number type" "$out" '.properties."Turn count" | has("number")' "true" || return 1
  assert_jq_path "Session minutes is number type" "$out" '.properties."Session minutes" | has("number")' "true" || return 1
  assert_jq_path "Timestamp is date type" "$out" '.properties."Timestamp" | has("date")' "true" || return 1

  # Source value
  assert_jq_path "Source value is auto-stop-hook" "$out" '.properties."Source".select.name' "auto-stop-hook" || return 1

  # parent uses data_source_id (NOT database_id — that broke prod once)
  assert_jq_path "parent uses data_source_id" "$out" '.parent | has("data_source_id")' "true" || return 1
  return 0
}

# ──────────────────────────────────────────────────────────────────────────────
# Run all 18 tests
# ──────────────────────────────────────────────────────────────────────────────
echo "Nazca Feedback Kit QA — 18 tests"
echo ""

run_test "01 recursion guard preset → no payload"           test_recursion_guard_set
run_test "02 recursion guard unset → normal run"            test_recursion_guard_unset
run_test "03 tool-result events filtered from turn count"   test_tool_result_filter
run_test "04 paired user/assistant transcript snippet"      test_transcript_pairs_extracted
run_test "05 secret redaction (ntn_/sk-/ghp_)"              test_secret_redaction
run_test "06 CLAUDE_CONFIG_DIR honored"                     test_claude_config_dir_honored
run_test "07 missing transcript → metadata-only payload"    test_missing_transcript
run_test "08 missing secrets → silent exit"                 test_missing_secrets
run_test "09 empty token/db ID → silent exit"               test_empty_token_or_db
run_test "10 cumulative checkpoint, first 10 turns"         test_cumulative_first_10
run_test "11 cumulative checkpoint cross-session"           test_cumulative_cross_session
run_test "12 cumulative checkpoint same-session idempotency" test_cumulative_idempotency_same_session
run_test "13 stop on SessionEnd always posts"               test_stop_session_end_always_posts
run_test "14 stop --max-turns=100 below threshold"          test_stop_max_turns_below_threshold
run_test "15 stop --max-turns=100 at/beyond threshold"      test_stop_max_turns_at_and_beyond_threshold
run_test "16 install.sh idempotency"                        test_install_idempotency
run_test "17 install.sh migrates Stop → SessionEnd"         test_install_migrates_stop_to_session_end
run_test "18 payload schema matches live Notion DB"         test_payload_schema_match

echo ""
echo "Results: $PASS passed, $FAIL failed"
if [ $FAIL -gt 0 ]; then
  echo ""
  echo "Failed tests:"
  for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done
  exit 1
fi
exit 0
