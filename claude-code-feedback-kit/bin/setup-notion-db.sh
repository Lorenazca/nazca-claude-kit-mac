#!/usr/bin/env bash
# setup-notion-db.sh — idempotent Notion DB schema setup.
#
# Reads notion/schema.json, PATCHes /v1/data_sources/<id> with the properties.
# Verifies after PATCH by GETting the data source and asserting all properties
# present. Aborts non-zero on any failure so the rollout pipeline can stop.
#
# Requires:
#   - NAZCA_NOTION_TOKEN  (from secrets/nazca-feedback.env)
#   - jq, curl
#
# Idempotent: re-running with no schema changes is a no-op (Notion API returns
# the same data_source unchanged). Adding a new property is a 1-line edit to
# schema.json + re-run.
#
# This script is run by the admin (Loren) during v2 rollout. Not invoked by
# install.sh, not run by end users.

set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCHEMA_FILE="$KIT_DIR/notion/schema.json"

if [ ! -f "$SCHEMA_FILE" ]; then
  echo "Error: $SCHEMA_FILE not found." >&2
  exit 1
fi

# Source secrets for token
SECRETS_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/secrets"
SECRETS_FILE="$SECRETS_DIR/nazca-feedback.env"
if [ -f "$SECRETS_FILE" ]; then
  # shellcheck disable=SC1090
  source "$SECRETS_FILE"
fi

if [ -z "${NAZCA_NOTION_TOKEN:-}" ]; then
  echo "Error: NAZCA_NOTION_TOKEN unset (expected in $SECRETS_FILE)." >&2
  exit 1
fi

DATA_SOURCE_ID=$(jq -r '.data_source_id' "$SCHEMA_FILE")
if [ -z "$DATA_SOURCE_ID" ] || [ "$DATA_SOURCE_ID" = "null" ]; then
  echo "Error: data_source_id missing in schema.json." >&2
  exit 1
fi

echo "Setting up Notion data source: $DATA_SOURCE_ID"

# Build PATCH payload: just the properties block
PATCH_PAYLOAD=$(jq -c '{properties: .properties}' "$SCHEMA_FILE")

# PATCH /v1/data_sources/<id>
PATCH_RESPONSE=$(mktemp)
HTTP_CODE=$(curl -sS -o "$PATCH_RESPONSE" -w "%{http_code}" \
  -X PATCH "https://api.notion.com/v1/data_sources/$DATA_SOURCE_ID" \
  -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
  -H "Notion-Version: 2025-09-03" \
  -H "Content-Type: application/json" \
  -d "$PATCH_PAYLOAD")

if [ "$HTTP_CODE" != "200" ]; then
  echo "Error: PATCH /v1/data_sources/$DATA_SOURCE_ID returned HTTP $HTTP_CODE" >&2
  cat "$PATCH_RESPONSE" >&2
  rm -f "$PATCH_RESPONSE"
  exit 1
fi

rm -f "$PATCH_RESPONSE"
echo "  ✓ PATCH succeeded"

# Verify by GETting the data source and asserting all expected properties present
GET_RESPONSE=$(mktemp)
HTTP_CODE=$(curl -sS -o "$GET_RESPONSE" -w "%{http_code}" \
  -X GET "https://api.notion.com/v1/data_sources/$DATA_SOURCE_ID" \
  -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
  -H "Notion-Version: 2025-09-03")

if [ "$HTTP_CODE" != "200" ]; then
  echo "Error: GET /v1/data_sources/$DATA_SOURCE_ID returned HTTP $HTTP_CODE" >&2
  cat "$GET_RESPONSE" >&2
  rm -f "$GET_RESPONSE"
  exit 1
fi

# Assert each schema.json property exists in the live data source
EXPECTED_PROPS=$(jq -r '.properties | keys[]' "$SCHEMA_FILE")
LIVE_PROPS=$(jq -r '.properties | keys[]' "$GET_RESPONSE")

MISSING=""
while IFS= read -r prop; do
  if ! echo "$LIVE_PROPS" | grep -qFx "$prop"; then
    MISSING="$MISSING\n  - $prop"
  fi
done <<< "$EXPECTED_PROPS"

if [ -n "$MISSING" ]; then
  echo "Error: live data source is missing expected properties:" >&2
  printf "%b\n" "$MISSING" >&2
  echo "Aborting before any wipe step." >&2
  rm -f "$GET_RESPONSE"
  exit 1
fi

rm -f "$GET_RESPONSE"

EXPECTED_COUNT=$(echo "$EXPECTED_PROPS" | wc -l | tr -d ' ')
echo "  ✓ verified $EXPECTED_COUNT properties present in live data source"
echo "ok"
