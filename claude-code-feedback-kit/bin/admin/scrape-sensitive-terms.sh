#!/usr/bin/env bash
# scrape-sensitive-terms.sh — one-time admin scrape of Nazca Notion DBs
# (Portfolio Companies, LPs, Active Deals, etc.) into a local sensitive-terms
# file at $CLAUDE_DIR/secrets/nazca-censor-terms.txt.
#
# The file is then read by lib/notion.sh's notion_redact() during feedback
# capture and matched terms are replaced with [Name] in the captured
# transcript before it POSTs to Notion. See docs/admin-scrape-runbook.md
# for the full admin workflow.
#
# This script is ADMIN-ONLY. It is NOT copied into ~/.claude/ by install.sh
# — admins run it from the git checkout. The output file is then distributed
# to team members via secure channel (Signal, encrypted email) — never via
# the repo.
#
# Idempotent: re-running overwrites the output file. Re-scrape recommended:
#   - after each new portfolio addition
#   - quarterly as a baseline refresh
#
# Required env (from $CLAUDE_DIR/secrets/nazca-feedback.env, or override):
#   NAZCA_NOTION_TOKEN  — Notion integration token scoped to the Nazca workspace
#                         AND shared with every DB in SCRAPE_DBS below.
#
# Usage:
#   bash bin/admin/scrape-sensitive-terms.sh             # writes to default path
#   bash bin/admin/scrape-sensitive-terms.sh -o /tmp/out # custom output path
#   bash bin/admin/scrape-sensitive-terms.sh --dry-run   # print to stdout
#
# Requires: curl, jq

set -euo pipefail

NOTION_API_BASE="https://api.notion.com/v1"
NOTION_API_VERSION="2025-09-03"

# ──────────────────────────────────────────────────────────────────────────────
# Configure the DBs to scrape.
# Format per entry: "DATA_SOURCE_ID|CATEGORY|HUMAN_NAME"
#   DATA_SOURCE_ID — the Notion data_source_id (not page_id) of the DB.
#   CATEGORY       — short tag baked into the output (PORTCO, LP, DEAL, etc.).
#                     Tolerated by notion_redact() but currently all map to [Name].
#   HUMAN_NAME     — human-readable name; only used in stdout logs for the admin.
#
# Admin: uncomment + fill in real DB IDs for your Nazca workspace.
# Find each DB's data_source_id via Notion's share menu → "Copy link to view"
# (the UUID after collection://) or by querying the data source via the API.
# ──────────────────────────────────────────────────────────────────────────────
SCRAPE_DBS=(
  # "11111111-1111-1111-1111-111111111111|PORTCO|Portfolio Companies"
  # "22222222-2222-2222-2222-222222222222|LP|Limited Partners"
  # "33333333-3333-3333-3333-333333333333|DEAL|Active Deals"
  # "44444444-4444-4444-4444-444444444444|FUND|Fund I-IV LPs"
)

# ──────────────────────────────────────────────────────────────────────────────
# Args
# ──────────────────────────────────────────────────────────────────────────────
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
OUTPUT_FILE="$CLAUDE_DIR/secrets/nazca-censor-terms.txt"
DRY_RUN=false

while [ $# -gt 0 ]; do
  case "$1" in
    -o|--output) OUTPUT_FILE="$2"; shift 2 ;;
    --dry-run)   DRY_RUN=true; shift ;;
    -h|--help)
      sed -n '2,/^$/p' "$0" | head -40
      exit 0
      ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

# ──────────────────────────────────────────────────────────────────────────────
# Sanity checks
# ──────────────────────────────────────────────────────────────────────────────
for cmd in curl jq; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: required tool '$cmd' not on PATH." >&2
    exit 1
  fi
done

# Source secrets if token not already set
if [ -z "${NAZCA_NOTION_TOKEN:-}" ]; then
  SECRETS_FILE="$CLAUDE_DIR/secrets/nazca-feedback.env"
  if [ -f "$SECRETS_FILE" ]; then
    # shellcheck disable=SC1090
    source "$SECRETS_FILE"
  fi
fi

if [ -z "${NAZCA_NOTION_TOKEN:-}" ]; then
  echo "Error: NAZCA_NOTION_TOKEN not set. Either:" >&2
  echo "  • export NAZCA_NOTION_TOKEN=ntn_... in your shell, or" >&2
  echo "  • create $CLAUDE_DIR/secrets/nazca-feedback.env with NAZCA_NOTION_TOKEN=ntn_..." >&2
  exit 1
fi

if [ ${#SCRAPE_DBS[@]} -eq 0 ]; then
  echo "Error: SCRAPE_DBS is empty. Edit $0 and uncomment/fill in the DB list at the top." >&2
  exit 1
fi

# ──────────────────────────────────────────────────────────────────────────────
# Query each DB. Paginates via Notion's start_cursor mechanism.
# For each page, extract the title-property text (Notion's "title" type is
# always exactly one property per DB, regardless of its display name).
# ──────────────────────────────────────────────────────────────────────────────
query_db() {
  local ds_id="$1"
  local category="$2"
  local cursor=""
  local body
  local resp
  resp=$(mktemp)
  trap 'rm -f "$resp"' RETURN

  while :; do
    if [ -n "$cursor" ]; then
      body=$(jq -cn --arg c "$cursor" '{start_cursor: $c, page_size: 100}')
    else
      body='{"page_size": 100}'
    fi

    local code
    code=$(curl -sS -o "$resp" -w "%{http_code}" \
      -X POST "$NOTION_API_BASE/data_sources/$ds_id/query" \
      -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
      -H "Notion-Version: $NOTION_API_VERSION" \
      -H "Content-Type: application/json" \
      -d "$body")

    if [ "$code" != "200" ]; then
      echo "  ! HTTP $code querying $ds_id — check that the integration token is shared with this DB" >&2
      cat "$resp" >&2
      return 1
    fi

    # Extract title from each page. Title property is the one with type:"title".
    # `properties | to_entries | map(select(.value.type == "title"))` finds it,
    # then `.value.title | map(.plain_text) | add` reconstructs the text.
    jq -r '
      .results[] |
      .properties |
      to_entries |
      map(select(.value.type == "title")) |
      .[0].value.title |
      map(.plain_text) | add // empty
    ' "$resp" | while IFS= read -r name; do
      [ -z "$name" ] && continue
      # Normalize whitespace (single spaces, trim)
      name=$(echo "$name" | tr -s '[:space:]' ' ' | sed -E 's/^ +| +$//g')
      [ -z "$name" ] && continue
      echo "$name|$category"
    done

    # Pagination
    local has_more next_cursor
    has_more=$(jq -r '.has_more' "$resp")
    next_cursor=$(jq -r '.next_cursor // empty' "$resp")
    if [ "$has_more" != "true" ] || [ -z "$next_cursor" ]; then
      break
    fi
    cursor="$next_cursor"
  done
}

# ──────────────────────────────────────────────────────────────────────────────
# Run the scrape, dedupe, emit.
# ──────────────────────────────────────────────────────────────────────────────
all_terms=$(mktemp)
trap 'rm -f "$all_terms"' EXIT

echo "Scraping ${#SCRAPE_DBS[@]} Notion DB(s)..." >&2

total_dbs_ok=0
total_terms_raw=0
for entry in "${SCRAPE_DBS[@]}"; do
  ds_id="${entry%%|*}"
  rest="${entry#*|}"
  category="${rest%%|*}"
  human_name="${rest#*|}"
  echo "  • $human_name ($category) — $ds_id" >&2
  count_before=$(wc -l < "$all_terms" | tr -d ' ')
  if query_db "$ds_id" "$category" >> "$all_terms"; then
    count_after=$(wc -l < "$all_terms" | tr -d ' ')
    delta=$((count_after - count_before))
    echo "      $delta term(s) scraped" >&2
    total_dbs_ok=$((total_dbs_ok + 1))
    total_terms_raw=$((total_terms_raw + delta))
  else
    echo "      FAILED" >&2
  fi
done

# Dedupe — sort by term text (left of |), keep first category encountered.
deduped=$(mktemp)
trap 'rm -f "$all_terms" "$deduped"' EXIT
awk -F'|' '!seen[$1]++' "$all_terms" > "$deduped"

term_count=$(wc -l < "$deduped" | tr -d ' ')

# Build the output file with a header.
output_content=$(cat <<EOF
# Nazca sensitive-terms list — scraped $(date -u +"%Y-%m-%dT%H:%M:%SZ")
# Source: $total_dbs_ok DB(s), $total_terms_raw raw rows -> $term_count unique terms.
# Format: <term>|<category>. Lines starting with # are ignored.
# Read by lib/notion.sh notion_redact() and matched as case-insensitive
# alternation; every match -> [Name] in the redacted Conversation field.
#
# DO NOT commit this file to git. It contains your portfolio in plaintext.
# Distribute to team members via secure channel only.

$(cat "$deduped")
EOF
)

if $DRY_RUN; then
  echo "$output_content"
  echo "" >&2
  echo "✓ DRY RUN — $term_count unique terms from $total_dbs_ok DB(s). Not written." >&2
else
  mkdir -p "$(dirname "$OUTPUT_FILE")"
  printf '%s\n' "$output_content" > "$OUTPUT_FILE"
  chmod 600 "$OUTPUT_FILE"
  echo "" >&2
  echo "✓ wrote $OUTPUT_FILE — $term_count unique terms from $total_dbs_ok DB(s) (chmod 600)" >&2
  echo "" >&2
  echo "Next steps:" >&2
  echo "  1. Inspect the file to confirm scraped names look right" >&2
  echo "  2. Distribute via secure channel (Signal, encrypted email)" >&2
  echo "  3. Each team member places it at \$CLAUDE_CONFIG_DIR/secrets/nazca-censor-terms.txt (chmod 600)" >&2
  echo "  4. Re-scrape after new portfolio additions or quarterly" >&2
fi
