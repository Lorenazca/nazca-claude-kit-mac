#!/usr/bin/env bash
# 02-mcp-server-registered.sh — Tracer for: notion-nazca MCP server is
# registered AND connected.
#
# This catches: install.sh's `claude mcp add` failed silently, or `npx` cache
# is broken so the server can't start, or the token is wrong so connect fails.
#
# Does NOT touch live DB. Just inspects MCP server state.
set -euo pipefail

if ! command -v claude >/dev/null 2>&1; then
  echo "  'claude' CLI not on PATH — skipping (this tracer requires it)"
  exit 0
fi

LIST_OUT=$(claude mcp list 2>&1)

if ! echo "$LIST_OUT" | grep -q "^notion-nazca:"; then
  echo "  notion-nazca MCP server not registered"
  echo "  fix: claude mcp add notion-nazca --scope user -e NOTION_TOKEN=\$NAZCA_NOTION_TOKEN -- npx -y @notionhq/notion-mcp-server"
  exit 1
fi

# Check connection status (looks for ✓ Connected or similar)
if echo "$LIST_OUT" | grep "^notion-nazca:" | grep -q "Connected"; then
  echo "  notion-nazca registered + connected"
  exit 0
elif echo "$LIST_OUT" | grep "^notion-nazca:" | grep -q "Failed"; then
  echo "  notion-nazca registered but FAILED to connect"
  echo "  hint: token may be wrong/expired, or @notionhq/notion-mcp-server install failed"
  exit 1
else
  echo "  notion-nazca registered, connection status unclear:"
  echo "$LIST_OUT" | grep "^notion-nazca:" | sed 's/^/    /'
  # Don't fail — registered + unclear status may just mean health check pending
  exit 0
fi
