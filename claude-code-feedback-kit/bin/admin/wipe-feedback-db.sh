#!/usr/bin/env bash
# wipe-feedback-db.sh — ADMIN-ONLY one-time tool to archive all rows in the
# team Feedback DB (e.g., before the v2 schema change).
#
# **NOT distributed to end users.** Lives in bin/admin/ — install.sh does NOT
# copy bin/admin/ to the user's $CLAUDE_DIR.
#
# Notion archives pages to trash; trash is recoverable for ~30 days, so this
# is not a hard delete.
#
# Required env (sourced from secrets file):
#   NAZCA_NOTION_TOKEN
# Required schema.json field:
#   data_source_id (the live DB id)
#
# Throttle: 100ms between PATCHes to stay safely under Notion's published
# 3-req/sec rate limit per integration.
#
# Safety:
#   - Refuses to run without --confirm flag.
#   - Prints "Found N rows. Archiving in 5 seconds. Ctrl-C to abort." with
#     a 5-second sleep to allow last-second abort.

set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCHEMA_FILE="$KIT_DIR/notion/schema.json"

# ──────────────────────────────────────────────────────────────────────────────
# Args
# ──────────────────────────────────────────────────────────────────────────────
CONFIRMED=false
for arg in "$@"; do
  case "$arg" in
    --confirm) CONFIRMED=true ;;
    -h|--help)
      echo "Usage: $0 --confirm"
      echo ""
      echo "ADMIN-ONLY. Archives all pages in the live Notion Feedback DB."
      echo "Without --confirm, this script refuses to run."
      exit 0
      ;;
    *) echo "Unknown flag: $arg" >&2; exit 1 ;;
  esac
done

if ! $CONFIRMED; then
  echo "This will archive ALL rows in the live Notion Feedback DB."
  echo "Re-run with --confirm to proceed."
  exit 1
fi

# ──────────────────────────────────────────────────────────────────────────────
# Source secrets
# ──────────────────────────────────────────────────────────────────────────────
SECRETS_FILE="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/secrets/nazca-feedback.env"
if [ -f "$SECRETS_FILE" ]; then
  # shellcheck disable=SC1090
  source "$SECRETS_FILE"
fi

if [ -z "${NAZCA_NOTION_TOKEN:-}" ]; then
  echo "Error: NAZCA_NOTION_TOKEN unset (expected in $SECRETS_FILE)." >&2
  exit 1
fi

if [ ! -f "$SCHEMA_FILE" ]; then
  echo "Error: $SCHEMA_FILE not found." >&2
  exit 1
fi

DATA_SOURCE_ID=$(jq -r '.data_source_id' "$SCHEMA_FILE")
if [ -z "$DATA_SOURCE_ID" ] || [ "$DATA_SOURCE_ID" = "null" ]; then
  echo "Error: data_source_id missing in schema.json." >&2
  exit 1
fi

# Source the notion lib for archive helper
# shellcheck source=../../lib/notion.sh
source "$KIT_DIR/lib/notion.sh"

# ──────────────────────────────────────────────────────────────────────────────
# Query all rows (paginated)
# ──────────────────────────────────────────────────────────────────────────────
echo "Querying data source $DATA_SOURCE_ID for all rows..."

ALL_IDS_FILE=$(mktemp)
NEXT_CURSOR=""
TOTAL=0
PAGE=0

while true; do
  PAGE=$((PAGE+1))
  if [ -n "$NEXT_CURSOR" ]; then
    QUERY_BODY=$(jq -c -n --arg c "$NEXT_CURSOR" '{page_size: 100, start_cursor: $c}')
  else
    QUERY_BODY='{"page_size": 100}'
  fi

  RESP_FILE=$(mktemp)
  HTTP_CODE=$(curl -sS -o "$RESP_FILE" -w "%{http_code}" \
    -X POST "https://api.notion.com/v1/data_sources/$DATA_SOURCE_ID/query" \
    -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
    -H "Notion-Version: 2025-09-03" \
    -H "Content-Type: application/json" \
    -d "$QUERY_BODY")

  if [ "$HTTP_CODE" != "200" ]; then
    echo "Error: query data source returned HTTP $HTTP_CODE on page $PAGE" >&2
    cat "$RESP_FILE" >&2
    rm -f "$RESP_FILE" "$ALL_IDS_FILE"
    exit 1
  fi

  PAGE_COUNT=$(jq '.results | length' "$RESP_FILE")
  jq -r '.results[].id' "$RESP_FILE" >> "$ALL_IDS_FILE"
  TOTAL=$((TOTAL + PAGE_COUNT))

  HAS_MORE=$(jq -r '.has_more' "$RESP_FILE")
  NEXT_CURSOR=$(jq -r '.next_cursor // ""' "$RESP_FILE")
  rm -f "$RESP_FILE"

  if [ "$HAS_MORE" != "true" ] || [ -z "$NEXT_CURSOR" ]; then
    break
  fi
done

if [ "$TOTAL" -eq 0 ]; then
  echo "No rows in data source. Nothing to wipe."
  rm -f "$ALL_IDS_FILE"
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# Confirm + countdown
# ──────────────────────────────────────────────────────────────────────────────
echo "Found $TOTAL rows. Archiving in 5 seconds. Ctrl-C to abort."
sleep 5

# ──────────────────────────────────────────────────────────────────────────────
# Archive each row, throttled
# ──────────────────────────────────────────────────────────────────────────────
ARCHIVED=0
FAILED=0
while IFS= read -r page_id; do
  [ -z "$page_id" ] && continue
  if notion_archive_page "$page_id"; then
    ARCHIVED=$((ARCHIVED+1))
    if [ $((ARCHIVED % 10)) -eq 0 ]; then
      echo "  ... $ARCHIVED / $TOTAL"
    fi
  else
    FAILED=$((FAILED+1))
    echo "  ! failed: $page_id" >&2
  fi
  # Throttle: 100ms between requests
  python3 -c "import time; time.sleep(0.1)"
done < "$ALL_IDS_FILE"

rm -f "$ALL_IDS_FILE"

echo ""
echo "Wiped: $ARCHIVED archived, $FAILED failed."
echo "Run bin/setup-notion-db.sh next (if not already run)."
