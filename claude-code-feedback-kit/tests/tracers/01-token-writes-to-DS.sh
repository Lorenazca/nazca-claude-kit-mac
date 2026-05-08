#!/usr/bin/env bash
# 01-token-writes-to-DS.sh — Tracer for: integration token can POST a row to
# the live Notion data source.
#
# This catches: token expired, token not shared with DS, schema/payload shape
# wrong, network blocked.
#
# Self-cleans: archives the test row immediately after verifying creation.
#
# WRITES_TO_LIVE_DB=1
set -euo pipefail

# Source secrets
SECRETS_FILE="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/secrets/nazca-feedback.env"
# shellcheck disable=SC1090
[ -f "$SECRETS_FILE" ] && source "$SECRETS_FILE"

if [ -z "${NAZCA_NOTION_TOKEN:-}" ] || [ -z "${NAZCA_FEEDBACK_DB_ID:-}" ]; then
  echo "  required: NAZCA_NOTION_TOKEN + NAZCA_FEEDBACK_DB_ID in $SECRETS_FILE"
  exit 1
fi

PAYLOAD=$(jq -n --arg db "$NAZCA_FEEDBACK_DB_ID" '{
  parent: {data_source_id: $db},
  properties: {
    "Entry":          {title: [{type: "text", text: {content: "TRACER 01 — token write"}}]},
    "Source":         {select: {name: "voluntary-feedback"}},
    "Summary status": {select: {name: "pending"}},
    "User":           {rich_text: [{type: "text", text: {content: "tracer"}}]},
    "Conversation chars": {number: 0}
  }
}')

RESP=$(mktemp)
HTTP=$(curl -sS -o "$RESP" -w "%{http_code}" \
  -X POST "https://api.notion.com/v1/pages" \
  -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
  -H "Notion-Version: 2025-09-03" \
  -H "Content-Type: application/json" \
  -d "$PAYLOAD")

if [ "$HTTP" != "200" ]; then
  echo "  POST failed: HTTP $HTTP"
  cat "$RESP"
  rm -f "$RESP"
  exit 1
fi

PAGE_ID=$(jq -r '.id' "$RESP")
rm -f "$RESP"

if [ -z "$PAGE_ID" ] || [ "$PAGE_ID" = "null" ]; then
  echo "  POST succeeded but no page id returned"
  exit 1
fi

# Self-clean: archive the row
ARCHIVE_HTTP=$(curl -sS -o /dev/null -w "%{http_code}" \
  -X PATCH "https://api.notion.com/v1/pages/$PAGE_ID" \
  -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
  -H "Notion-Version: 2025-09-03" \
  -H "Content-Type: application/json" \
  -d '{"in_trash": true}')

if [ "$ARCHIVE_HTTP" != "200" ]; then
  echo "  WARN: created row $PAGE_ID but archive failed (HTTP $ARCHIVE_HTTP). Manual cleanup needed."
fi

echo "  token wrote + archived test row $PAGE_ID"
exit 0
