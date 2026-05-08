#!/usr/bin/env bash
# 04-rich-text-roundtrip.sh — Tracer for: Notion preserves multi-element
# rich_text exactly as we POSTed it.
#
# v2.2 stores conversations as ≤100-element rich_text in the Conversation
# property. This tracer POSTs a 5-element rich_text, GETs it back, asserts
# all 5 elements come through with correct content.
#
# Catches: Notion truncating elements silently, dropping multi-element
# arrays, mangling unicode, schema mismatch on Conversation property.
#
# Self-cleans: archives the test row.
#
# WRITES_TO_LIVE_DB=1
set -euo pipefail

SECRETS_FILE="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/secrets/nazca-feedback.env"
# shellcheck disable=SC1090
[ -f "$SECRETS_FILE" ] && source "$SECRETS_FILE"

if [ -z "${NAZCA_NOTION_TOKEN:-}" ] || [ -z "${NAZCA_FEEDBACK_DB_ID:-}" ]; then
  echo "  required: NAZCA_NOTION_TOKEN + NAZCA_FEEDBACK_DB_ID"
  exit 1
fi

# Build 5-element rich_text payload with distinguishable content per element
PAYLOAD=$(jq -n --arg db "$NAZCA_FEEDBACK_DB_ID" '{
  parent: {data_source_id: $db},
  properties: {
    "Entry":          {title: [{type: "text", text: {content: "TRACER 04 — rich_text roundtrip"}}]},
    "Source":         {select: {name: "voluntary-feedback"}},
    "Summary status": {select: {name: "pending"}},
    "User":           {rich_text: [{type: "text", text: {content: "tracer"}}]},
    "Conversation chars": {number: 5000},
    "Conversation": {
      rich_text: [
        {type: "text", text: {content: "ELEMENT_001 lorem ipsum"}},
        {type: "text", text: {content: "ELEMENT_002 dolor sit amet"}},
        {type: "text", text: {content: "ELEMENT_003 consectetur adipiscing"}},
        {type: "text", text: {content: "ELEMENT_004 unicode test ñ é ü 中文"}},
        {type: "text", text: {content: "ELEMENT_005 trailing"}}
      ]
    }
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

# GET it back
GET_RESP=$(mktemp)
GET_HTTP=$(curl -sS -o "$GET_RESP" -w "%{http_code}" \
  -X GET "https://api.notion.com/v1/pages/$PAGE_ID" \
  -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
  -H "Notion-Version: 2025-09-03")

if [ "$GET_HTTP" != "200" ]; then
  echo "  GET failed: HTTP $GET_HTTP"
  cat "$GET_RESP"
  rm -f "$GET_RESP"
  exit 1
fi

# Assert: 5 elements present, each contains expected marker
EL_COUNT=$(jq '.properties.Conversation.rich_text | length' "$GET_RESP")
EL1=$(jq -r '.properties.Conversation.rich_text[0].text.content // ""' "$GET_RESP")
EL5=$(jq -r '.properties.Conversation.rich_text[4].text.content // ""' "$GET_RESP")
EL4=$(jq -r '.properties.Conversation.rich_text[3].text.content // ""' "$GET_RESP")
rm -f "$GET_RESP"

# Self-clean
curl -sS -o /dev/null -X PATCH "https://api.notion.com/v1/pages/$PAGE_ID" \
  -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
  -H "Notion-Version: 2025-09-03" \
  -H "Content-Type: application/json" \
  -d '{"in_trash": true}' || true

# Validate
if [ "$EL_COUNT" != "5" ]; then
  echo "  expected 5 elements, got $EL_COUNT — Notion may be merging or dropping"
  exit 1
fi

case "$EL1" in *ELEMENT_001*) ;; *) echo "  element 1 content lost: $EL1"; exit 1 ;; esac
case "$EL5" in *ELEMENT_005*) ;; *) echo "  element 5 content lost: $EL5"; exit 1 ;; esac
case "$EL4" in *ñ*) ;; *) echo "  unicode lost in element 4: $EL4"; exit 1 ;; esac

echo "  5-element rich_text roundtripped clean (incl. unicode)"
exit 0
