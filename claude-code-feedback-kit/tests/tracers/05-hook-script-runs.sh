#!/usr/bin/env bash
# 05-hook-script-runs.sh — Tracer for: the SessionEnd hook script can actually
# execute end-to-end against a real transcript, build a payload, and pass
# validation — without crashing on environment or path issues.
#
# This catches: hook script syntax error, missing dependency (jq, python3),
# wrong lib paths, schema validation failure on a real-shaped transcript.
#
# Uses DRYRUN — no Notion writes. Just confirms the pipeline runs clean.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FIXTURE_SRC="$KIT_DIR/tests/fixtures/transcript-clean-15-turns.jsonl"

if [ ! -f "$FIXTURE_SRC" ]; then
  echo "  fixture missing: $FIXTURE_SRC"
  exit 1
fi

# Source secrets so capture has token for env (it won't actually POST in DRYRUN)
SECRETS_FILE="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/secrets/nazca-feedback.env"
# shellcheck disable=SC1090
[ -f "$SECRETS_FILE" ] && source "$SECRETS_FILE"

# Copy fixture to a unique-named temp file so the capture lib's sid (derived
# from basename when no stdin sid given) is unique per run. Prevents state
# idempotency from skipping repeat tracer invocations.
TMP_FIXTURE="/tmp/tracer-05-$(date +%s%N)-$$.jsonl"
cp "$FIXTURE_SRC" "$TMP_FIXTURE"
trap 'rm -f "$TMP_FIXTURE"' EXIT

OUT=$(FEEDBACK_HOOK_DRYRUN=1 \
      SCHEMA_FILE="$KIT_DIR/notion/schema.json" \
      bash "$KIT_DIR/lib/feedback-capture.sh" "$TMP_FIXTURE" 2>&1)

# Must contain the BEGIN/END markers
if ! echo "$OUT" | grep -q "==BEGIN PAYLOAD=="; then
  echo "  hook ran but no payload produced"
  echo "$OUT" | tail -10 | sed 's/^/    /'
  exit 1
fi

if ! echo "$OUT" | grep -q "==END PAYLOAD=="; then
  echo "  payload start marker found but no end — script crashed mid-payload"
  exit 1
fi

# Extract + validate payload via the validator
PAYLOAD=$(echo "$OUT" | awk '/^==BEGIN PAYLOAD==$/{flag=1; next} /^==END PAYLOAD==$/{flag=0} flag')

if [ -z "$PAYLOAD" ]; then
  echo "  payload extraction failed"
  exit 1
fi

source "$KIT_DIR/lib/notion.sh"
if ! VAL=$(notion_validate_payload "$PAYLOAD" "$KIT_DIR/notion/schema.json" 2>&1); then
  echo "  payload validation failed against schema:"
  echo "  $VAL"
  exit 1
fi

if [ "$VAL" != "ok" ]; then
  echo "  validator unexpected: $VAL"
  exit 1
fi

echo "  hook ran end-to-end + payload validated"
exit 0
