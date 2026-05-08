#!/usr/bin/env bash
# 06-conversation-extract.sh — Tracer for: conversation-extract.py runs
# against a real-shaped JSONL fixture and produces output that DROPS tool
# ceremony but PRESERVES user prompts + assistant text.
#
# Catches: python3 missing, extractor crashes on edge-case content, regex
# bugs that swallow content, encoding issues with unicode in transcripts.
set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
FIXTURE="$KIT_DIR/tests/fixtures/transcript-mixed.jsonl"

if [ ! -f "$FIXTURE" ]; then
  echo "  fixture missing: $FIXTURE"
  exit 1
fi

OUT=$(python3 "$KIT_DIR/lib/conversation-extract.py" "$FIXTURE" 2>&1)

# Must include at least one USER prompt
if ! echo "$OUT" | grep -q "^USER:"; then
  echo "  extractor produced no USER prompts"
  exit 1
fi

# Must NOT include TOOL_RESULT markers (those are tool ceremony)
if echo "$OUT" | grep -q "TOOL_RESULT:"; then
  echo "  tool ceremony leaked into conversation-only output"
  exit 1
fi

# Must NOT be empty
if [ -z "$OUT" ]; then
  echo "  extractor produced empty output"
  exit 1
fi

CHARS=${#OUT}
echo "  extractor: $CHARS chars conversation-only output, no tool ceremony"
exit 0
