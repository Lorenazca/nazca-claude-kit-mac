#!/usr/bin/env bash
# lib/notion.sh — Notion API helpers + redaction + payload validation.
#
# Provides:
#   notion_redact TEXT             - apply baseline secret-scrubbing regex.
#   notion_validate_payload PAYLOAD SCHEMA - assert all property names + select
#                                              values are in the schema allowlists.
#                                              Echoes "ok" or non-zero with errors.
#   notion_create_page PAYLOAD     - POST /v1/pages, echoes new page id.
#   notion_post_chunked_blocks PAGE_ID TEXT - chunk text into <=1900-char
#                                              code blocks, append as children.
#   notion_archive_page PAGE_ID    - PATCH page in_trash:true (used by admin wipe).
#
# Requires NAZCA_NOTION_TOKEN in env.

NOTION_API_BASE="https://api.notion.com/v1"
NOTION_API_VERSION="2025-09-03"

# notion_redact TEXT — echoes redacted text. Conservative regex; replaces
# matched substrings with "[REDACTED_<KIND>]". Patterns:
#   - Notion integration tokens: ntn_…
#   - Anthropic API keys:        sk-ant-…  (and generic sk-…)
#   - GitHub PATs:               ghp_…  ghs_…  github_pat_…
#   - Slack bot tokens:          xoxb-…  xoxa-…  xoxp-…
#   - AWS access keys:           AKIA[A-Z0-9]{16}
#   - JWTs (3-segment dotted):   eyJ…\.eyJ…\..+
notion_redact() {
  local text="$1"
  # Use python for regex; bash regex is fragile cross-platform.
  python3 -c '
import sys, re
text = sys.stdin.read()
patterns = [
    # Thresholds set to capture short test/dev tokens too (real production
    # tokens are 40-50+ chars; we redact at 16+ to be conservative).
    (r"ntn_[A-Za-z0-9]{16,}",                   "[REDACTED_NOTION_TOKEN]"),
    (r"sk-ant-[A-Za-z0-9_\-]{16,}",             "[REDACTED_ANTHROPIC_KEY]"),
    (r"\bsk-[A-Za-z0-9_\-]{16,}",               "[REDACTED_API_KEY]"),
    (r"ghp_[A-Za-z0-9]{16,}",                   "[REDACTED_GITHUB_PAT]"),
    (r"ghs_[A-Za-z0-9]{16,}",                   "[REDACTED_GITHUB_PAT]"),
    (r"github_pat_[A-Za-z0-9_]{20,}",           "[REDACTED_GITHUB_PAT]"),
    (r"xox[abp]-[A-Za-z0-9\-]{16,}",            "[REDACTED_SLACK_TOKEN]"),
    (r"\bAKIA[A-Z0-9]{16}\b",                   "[REDACTED_AWS_ACCESS_KEY]"),
    (r"eyJ[A-Za-z0-9_=\-]+\.eyJ[A-Za-z0-9_=\-]+\.[A-Za-z0-9_=+/\-]+", "[REDACTED_JWT]"),
]
for pat, repl in patterns:
    text = re.sub(pat, repl, text)
sys.stdout.write(text)
' <<< "$text"
}

# notion_validate_payload PAYLOAD_JSON SCHEMA_PATH
# Asserts every property name in PAYLOAD.properties exists in SCHEMA.properties,
# and every select/multi_select VALUE is in the schema allowlist.
# Echoes "ok" on success; on failure, echoes errors and returns non-zero.
notion_validate_payload() {
  local payload="$1"
  local schema_file="$2"

  if [ ! -f "$schema_file" ]; then
    echo "validator: schema file not found: $schema_file" >&2
    return 2
  fi

  # Compare property names
  local errors=""

  # Check property names exist in schema
  local payload_props schema_props
  payload_props=$(echo "$payload" | jq -r '.properties | keys[]?' 2>/dev/null || true)
  schema_props=$(jq -r '.properties | keys[]' "$schema_file")

  while IFS= read -r prop; do
    [ -z "$prop" ] && continue
    if ! echo "$schema_props" | grep -qFx "$prop"; then
      errors="$errors\n  unknown property: $prop"
    fi
  done <<< "$payload_props"

  # Check select values
  while IFS= read -r prop; do
    [ -z "$prop" ] && continue
    local prop_type
    prop_type=$(jq -r --arg p "$prop" '(.properties[$p] // {}) | keys[0] // empty' "$schema_file")
    case "$prop_type" in
      select)
        local val
        val=$(echo "$payload" | jq -r --arg p "$prop" '.properties[$p].select.name // empty')
        if [ -n "$val" ]; then
          if ! jq -e --arg p "$prop" --arg v "$val" \
              '.properties[$p].select.options[] | select(.name == $v)' \
              "$schema_file" >/dev/null 2>&1; then
            errors="$errors\n  $prop = '$val' not in allowlist"
          fi
        fi
        ;;
      multi_select)
        local vals
        vals=$(echo "$payload" | jq -r --arg p "$prop" '.properties[$p].multi_select[]?.name // empty')
        while IFS= read -r v; do
          [ -z "$v" ] && continue
          if ! jq -e --arg p "$prop" --arg v "$v" \
              '.properties[$p].multi_select.options[] | select(.name == $v)' \
              "$schema_file" >/dev/null 2>&1; then
            errors="$errors\n  $prop has '$v' not in allowlist"
          fi
        done <<< "$vals"
        ;;
    esac
  done <<< "$payload_props"

  if [ -n "$errors" ]; then
    printf "validator: payload failed schema check:%b\n" "$errors" >&2
    return 1
  fi

  echo "ok"
}

# notion_create_page PAYLOAD_JSON — POST /v1/pages, echoes the new page id.
# Returns non-zero if HTTP != 200.
notion_create_page() {
  local payload="$1"
  if [ -z "${NAZCA_NOTION_TOKEN:-}" ]; then
    echo "notion: NAZCA_NOTION_TOKEN unset" >&2
    return 1
  fi
  local resp; resp=$(mktemp)
  local code
  code=$(curl -sS -o "$resp" -w "%{http_code}" \
    -X POST "$NOTION_API_BASE/pages" \
    -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
    -H "Notion-Version: $NOTION_API_VERSION" \
    -H "Content-Type: application/json" \
    -d "$payload")
  if [ "$code" != "200" ]; then
    echo "notion: POST /pages -> HTTP $code" >&2
    cat "$resp" >&2
    rm -f "$resp"
    return 1
  fi
  jq -r '.id' "$resp"
  rm -f "$resp"
}

# notion_post_chunked_blocks PAGE_ID TEXT — chunks TEXT into ~1900-char windows
# and appends each as a code block child of PAGE_ID.
notion_post_chunked_blocks() {
  local page_id="$1"
  local text="$2"

  if [ -z "$text" ]; then return 0; fi

  # Use python to chunk by char count (handles unicode safely).
  local chunks_file; chunks_file=$(mktemp)
  python3 -c '
import sys, json
text = sys.stdin.read()
WINDOW = 1900
chunks = [text[i:i+WINDOW] for i in range(0, len(text), WINDOW)]
print(json.dumps(chunks))
' <<< "$text" > "$chunks_file"

  local total_chunks
  total_chunks=$(jq -r 'length' "$chunks_file")
  if [ "$total_chunks" -eq 0 ]; then
    rm -f "$chunks_file"
    return 0
  fi

  # Build PATCH payload with all chunks as code blocks
  local children_json
  children_json=$(jq -c '
    [ .[] | {
        object: "block",
        type: "code",
        code: {
          language: "plain text",
          rich_text: [{type: "text", text: {content: .}}]
        }
      }
    ]
  ' "$chunks_file")
  rm -f "$chunks_file"

  local patch_payload
  patch_payload=$(jq -c -n --argjson children "$children_json" '{children: $children}')

  local resp; resp=$(mktemp)
  local code
  code=$(curl -sS -o "$resp" -w "%{http_code}" \
    -X PATCH "$NOTION_API_BASE/blocks/$page_id/children" \
    -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
    -H "Notion-Version: $NOTION_API_VERSION" \
    -H "Content-Type: application/json" \
    -d "$patch_payload")
  if [ "$code" != "200" ]; then
    echo "notion: PATCH blocks/$page_id/children -> HTTP $code" >&2
    cat "$resp" >&2
    rm -f "$resp"
    return 1
  fi
  rm -f "$resp"
  echo "$total_chunks"
}

# notion_archive_page PAGE_ID — sets in_trash:true on a page.
notion_archive_page() {
  local page_id="$1"
  local resp; resp=$(mktemp)
  local code
  code=$(curl -sS -o "$resp" -w "%{http_code}" \
    -X PATCH "$NOTION_API_BASE/pages/$page_id" \
    -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
    -H "Notion-Version: $NOTION_API_VERSION" \
    -H "Content-Type: application/json" \
    -d '{"in_trash": true}')
  if [ "$code" != "200" ]; then
    echo "notion: PATCH pages/$page_id -> HTTP $code" >&2
    cat "$resp" >&2
    rm -f "$resp"
    return 1
  fi
  rm -f "$resp"
}
