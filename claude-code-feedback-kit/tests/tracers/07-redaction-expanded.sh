#!/usr/bin/env bash
# 07-redaction-expanded.sh — Tracer for v2.4 redaction expansion: PII,
# money, multi-word proper-noun names, and the local sensitive-terms file.
#
# Catches: a new pattern stopped firing (regex regression), a pattern's
# replacement label changed shape, the local-terms-file loader broke, or
# the redaction pass silently dropped output. Uses DRYRUN — no Notion writes.
#
# This tracer creates an isolated sandbox CLAUDE_CONFIG_DIR with a test
# terms file so it doesn't depend on (or pollute) the admin's distributed
# nazca-censor-terms.txt.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FIXTURE_SRC="$KIT_DIR/tests/fixtures/transcript-with-pii-money-names.jsonl"
TERMS_SRC="$KIT_DIR/tests/fixtures/nazca-censor-terms-test.txt"

if [ ! -f "$FIXTURE_SRC" ]; then
  echo "  fixture missing: $FIXTURE_SRC"
  exit 1
fi
if [ ! -f "$TERMS_SRC" ]; then
  echo "  terms fixture missing: $TERMS_SRC"
  exit 1
fi

# Build an isolated sandbox CLAUDE_CONFIG_DIR. Use NAZCA_NOTION_TOKEN +
# NAZCA_FEEDBACK_DB_ID from the real secrets file (DRYRUN won't actually
# POST, but feedback-capture.sh requires non-empty token + DB to proceed).
REAL_SECRETS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/secrets/nazca-feedback.env"
if [ ! -f "$REAL_SECRETS" ]; then
  echo "  real secrets missing: $REAL_SECRETS (need NAZCA_NOTION_TOKEN + DB_ID even for DRYRUN)"
  exit 1
fi

SANDBOX=$(mktemp -d)
trap 'rm -rf "$SANDBOX"' EXIT
mkdir -p "$SANDBOX/secrets" "$SANDBOX/state" "$SANDBOX/logs"
cp "$REAL_SECRETS" "$SANDBOX/secrets/nazca-feedback.env"
cp "$TERMS_SRC" "$SANDBOX/secrets/nazca-censor-terms.txt"

# Copy fixture to a unique temp path so SID is unique per run.
TMP_FIXTURE="$SANDBOX/tracer-07-$(date +%s%N)-$$.jsonl"
cp "$FIXTURE_SRC" "$TMP_FIXTURE"

OUT=$(CLAUDE_CONFIG_DIR="$SANDBOX" \
      FEEDBACK_HOOK_DRYRUN=1 \
      SCHEMA_FILE="$KIT_DIR/notion/schema.json" \
      bash "$KIT_DIR/lib/feedback-capture.sh" "$TMP_FIXTURE" 2>&1)

# Markers present?
if ! echo "$OUT" | grep -q "==BEGIN PAYLOAD=="; then
  echo "  hook ran but no payload produced"
  echo "$OUT" | tail -10 | sed 's/^/    /'
  exit 1
fi
if ! echo "$OUT" | grep -q "==END PAYLOAD=="; then
  echo "  payload start marker found but no end — script crashed mid-payload"
  exit 1
fi

PAYLOAD=$(echo "$OUT" | awk '/^==BEGIN PAYLOAD==$/{flag=1; next} /^==END PAYLOAD==$/{flag=0} flag')
if [ -z "$PAYLOAD" ]; then
  echo "  payload extraction failed"
  exit 1
fi

# Pull the redacted conversation text out of the payload.
CONV=$(echo "$PAYLOAD" | jq -r '.properties.Conversation.rich_text | map(.text.content) | join("")')
if [ -z "$CONV" ]; then
  echo "  Conversation property empty in payload"
  exit 1
fi

fail=0
check_present() {
  local label="$1" expected="$2"
  if ! echo "$CONV" | grep -qF "$expected"; then
    echo "  [$label] expected '$expected' in redacted conversation, not found"
    fail=1
  fi
}
check_absent() {
  local label="$1" pattern="$2"
  if echo "$CONV" | grep -qE "$pattern"; then
    echo "  [$label] raw match still present: pattern=$pattern"
    echo "  in: $(echo "$CONV" | grep -oE "$pattern" | head -3)"
    fail=1
  fi
}

# Each new category should produce its label.
check_present "email"          "[Email]"
check_present "phone"          "[Phone]"
check_present "ssn"            "[SSN]"
check_present "money"          '$$$'
check_present "multi-word name" "[Name]"
# Existing token redaction still works.
check_present "notion token"   "[REDACTED_NOTION_TOKEN]"

# No raw sensitive content survives.
check_absent "raw email"        "[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}"
check_absent "raw SSN"          "[0-9]{3}-[0-9]{2}-[0-9]{4}"
check_absent "raw phone digits" "[0-9]{3}[-.][0-9]{3}[-.][0-9]{4}"
check_absent "raw notion token" "ntn_[A-Za-z0-9]{16,}"
check_absent "raw money"        "\\\$[0-9]"

# Local terms file: FakePortco / BetaCorp / ProjectPhoenix should NOT appear.
check_absent "local term FakePortco"     "FakePortco"
check_absent "local term BetaCorp"       "BetaCorp"
check_absent "local term ProjectPhoenix" "ProjectPhoenix"

# Pass-through sanity: technical single-word terms should NOT be redacted.
check_present "passes through Python"  "Python"
check_present "passes through Claude"  "Claude"
check_present "passes through MCP"     "MCP"
check_present "passes through Notion"  "Notion"

if [ $fail -ne 0 ]; then
  echo ""
  echo "  full redacted Conversation:"
  echo "$CONV" | sed 's/^/    /'
  exit 1
fi

echo "  redaction expanded: PII + money + names + local terms all caught; tech terms pass through"
exit 0
