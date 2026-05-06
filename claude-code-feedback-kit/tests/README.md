# Nazca Feedback Kit — QA Test Suite

Sandboxed regression tests for the production hooks. No real Notion writes.
No real `claude` CLI calls.

## Run

```bash
bash claude-code-feedback-kit/tests/run-qa.sh
```

Expected output ends with `Results: 18 passed, 0 failed`. Exits 0 on success,
1 if any test fails.

## Requirements

- `bash` (4+ or 3.2 with the helpers it uses)
- `jq` (used by tests and by hooks)
- `mktemp -d` (used by every sandbox)

## How tests are isolated

Every test runs inside a fresh sandbox created by `setup_sandbox` in
`lib.sh`:

- `HOME=$SANDBOX` (mktemp -d)
- `CLAUDE_CONFIG_DIR=$SANDBOX/.claude` — hooks honor this; nothing leaks to
  the user's real `~/.claude`
- `secrets/`, `logs/`, `state/`, `hooks/` are created
- A fake `nazca-feedback.env` is written with `NAZCA_NOTION_TOKEN=ntn_FAKE`
  and `NAZCA_FEEDBACK_DB_ID=fake-ds-id`

Hooks are fired with `FEEDBACK_HOOK_DRYRUN=1` so they print the would-be
Notion POST payload to stdout instead of POSTing. `FEEDBACK_HOOK_NO_SUMMARY=1`
is also set by default to skip the LLM summary step (the hook also skips it
under DRYRUN regardless).

`cleanup_sandbox` runs after every test (pass or fail) and `rm -rf`s the
sandbox dir. Tests cannot leak state to one another.

## What each test covers

| # | Name | Verifies |
|---|---|---|
| 01 | recursion guard preset → no payload | `_NAZCA_FEEDBACK_HOOK_RUNNING=1` makes both hooks exit 0 silently. Stop hook logs the skip. |
| 02 | recursion guard unset → normal run | Hook runs and emits a payload. Source still exports `_NAZCA_FEEDBACK_HOOK_RUNNING=1` before any nested invocation. |
| 03 | tool-result filter | A transcript with 5 human prompts + 5 tool-result events reports `Turn count = 5`. Catches the regression where tool-result `type:user` events inflate the count. |
| 04 | paired transcript snippet | `Recent transcript` field contains `USER:` and `ASSISTANT:` prefixed lines and excludes `tool_use` / `thinking` blocks. |
| 05 | secret redaction | `ntn_…`, `sk-…`, `ghp_…` patterns in user prompts are replaced with `[REDACTED_*]` markers. |
| 06 | `CLAUDE_CONFIG_DIR` honored | Hook reads secrets and writes logs into the sandbox tree, not the user's real config. |
| 07 | missing transcript | Stop hook still posts a metadata-only payload (turn count 0, empty messages). |
| 08 | missing secrets | Hook exits 0 with no payload and no log noise. |
| 09 | empty token / DB ID | Hook exits 0 silently when token or DB ID is set to empty string. |
| 10 | cumulative checkpoint, first 10 turns | Single session: hook stays silent for turns 1–9, fires once at turn 10. State file's `last_checkpoint_at` advances to 10. |
| 11 | cumulative checkpoint cross-session | Pre-seed cumulative=7 from session A. Session B sends 3 prompts → cumulative reaches 10 → fires. |
| 12 | cumulative checkpoint same-session idempotency | Two consecutive fires from the same session at the same turn count don't double-emit. Lock + delta logic. |
| 13 | stop on SessionEnd always posts | No `--max-turns` flag → hook ignores cumulative state, always posts. Entry title starts with `Session: `. |
| 14 | stop `--max-turns=100` below threshold | Cumulative=49 + 1 = 50 → no post. |
| 15 | stop `--max-turns=100` at/beyond threshold | Cumulative=100 → fires (Long-session entry). Cumulative=110 with `last_stop_at=100` → no fire. Cumulative=200 → fires again. |
| 16 | `install.sh` idempotency | Running `install.sh --with-hooks` twice yields exactly one of each hook entry. |
| 17 | `install.sh` Stop → SessionEnd migration | Pre-existing `Stop` event wired to feedback-stop is removed; new `SessionEnd` entry added (regression on the per-turn-fire bug from prod). |
| 18 | payload schema | All 11 expected properties present with correct types. Source = `auto-stop-hook`. Parent uses `data_source_id` (not `database_id` — that broke prod once). |

## How to add a new test

1. Add a `test_<name>` function in `run-qa.sh` that returns 0 on pass / 1
   on fail.
2. Use the helpers in `lib.sh`:
   - `fire_hook <hook_name> <transcript_path> [extra_args...]` — fires in
     DRYRUN, returns the payload on stdout.
   - `seed_state <user> <cumulative> <last_checkpoint> <last_stop>` —
     pre-populates the state file for the cumulative-counter tests.
   - `read_state_field <user> <field>` — reads back from the state file.
   - `assert_eq`, `assert_contains`, `assert_not_contains`, `assert_jq_path`,
     `assert_not_empty`, `assert_empty` — all log expected vs actual on fail.
3. Set `SESSION_ID_OVERRIDE="..."` before `fire_hook` if the test needs a
   specific session id (most cumulative-state tests do).
4. Register the function in the `run_test` block at the bottom of
   `run-qa.sh`.
5. If you need a new fixture transcript, add it under `fixtures/` as a
   `.jsonl` file. Match the schema of the real Claude Code transcript:
   each line is one event, `type` is `user` or `assistant`,
   `message.content` is a string for user prompts and an array of typed
   parts for assistant turns.

## Files

```
tests/
├── run-qa.sh           # main runner; 18 test cases
├── lib.sh              # shared helpers (sandbox, fire_hook, asserts)
├── README.md           # this file
├── stubs/
│   └── claude          # fake claude CLI; returns canned summary on --print
└── fixtures/
    ├── transcript-clean-15-turns.jsonl  # 15 human prompts, no tool results
    ├── transcript-mixed.jsonl           # 5 humans + 5 tool-result events
    ├── transcript-with-secrets.jsonl    # prompts containing ntn_/sk-/ghp_
    └── transcript-pairs.jsonl           # alternating user + assistant text
```
