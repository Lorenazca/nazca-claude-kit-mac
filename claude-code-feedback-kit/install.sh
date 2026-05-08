#!/usr/bin/env bash
# install.sh — Nazca Claude Code Feedback Kit (v2.2) installer.
#
# Two install modes:
#
# 1) DEFAULT (no flags) — MCP-only mode.
#    Installs slash command + 2 skills (capturing-feedback +
#    logging-this-conversation). NO token, NO hooks, NO cron.
#    User connects via /mcp to their Notion (claude.ai connector),
#    which must reach the Nazca workspace where the Feedback DB lives.
#
# 2) --with-hooks — Full async capture mode.
#    Adds the SessionEnd hook + daily 4am cron + lib helpers + state file.
#    Prompts for token + DB ID + display name + transcript opt-out.
#    Registers the `notion-nazca` MCP server (token-backed).
#    Installs LaunchAgent for the daily cron.
#
# bin/admin/* is NEVER copied — admin tools (wipe, summarize-pending) live
# in the git checkout only. Admin runs them from there.
#
# Idempotent + upgrade-aware:
# - Re-running default install just refreshes slash + skills.
# - Re-running with --with-hooks reuses existing secrets if present.

set -euo pipefail

WITH_HOOKS=""  # tri-state: "" (unset → prompt), "true", "false"
for arg in "$@"; do
  case "$arg" in
    --with-hooks) WITH_HOOKS=true ;;
    --no-hooks)   WITH_HOOKS=false ;;
    -h|--help)
      cat <<EOF
Usage: $0 [--with-hooks | --no-hooks]
  (no flag)     Prompts interactively for which mode to install
  --with-hooks  Skip prompt; install full kit (slash + skills + SessionEnd hook
                + daily cron). Requires Notion integration token.
  --no-hooks    Skip prompt; install slash + skills only. No token needed,
                but your claude.ai Notion connector must reach the Nazca workspace.
EOF
      exit 0
      ;;
    *) echo "Unknown flag: $arg" >&2; exit 1 ;;
  esac
done

# Interactive mode prompt — only if no flag was passed.
if [ -z "$WITH_HOOKS" ]; then
  cat <<'EOF'

──────────────────────────────────────────────────────────────────────────
Nazca Feedback Kit — install mode

This kit captures Claude Code feedback to a shared Nazca Notion DB. Two
install modes — pick the one that matches your situation:

  [1] WITH async capture (hooks + daily cron)
      • Slash + skills (/team-feedback, capturing-feedback, logging-this-conversation)
      • PLUS: SessionEnd hook captures conversation when Claude Code exits
      • PLUS: daily 4am cron catches sessions that don't end via Ctrl+C
      • Requires: Notion integration token from your team admin (paste below)
      • Best for: power users + admins; gets the most signal automatically

  [2] WITHOUT async capture (slash + skills only)
      • Slash + skills only — captures feedback when YOU type /team-feedback
        or a skill triggers
      • No background capture, no token needed
      • Requires: your claude.ai Notion connector reaches the Nazca workspace
        (i.e., your claude.ai is connected to the nazcavc workspace, OR an
        admin has shared the Feedback DB with your personal connector)
      • Best for: privacy-conscious users; per-user opt-out by default

──────────────────────────────────────────────────────────────────────────
EOF
  while true; do
    read -r -p "Pick install mode [1=with-hooks, 2=slash+skills-only]: " MODE_CHOICE
    case "$MODE_CHOICE" in
      1) WITH_HOOKS=true; break ;;
      2) WITH_HOOKS=false; break ;;
      *) echo "  Please enter 1 or 2." ;;
    esac
  done
  echo ""
fi

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

# ──────────────────────────────────────────────────────────────────────────────
# 1. Sanity checks
# ──────────────────────────────────────────────────────────────────────────────
if [ ! -d "$CLAUDE_DIR" ]; then
  echo "Error: $CLAUDE_DIR does not exist. Install Claude Code first." >&2
  exit 1
fi

if $WITH_HOOKS; then
  for cmd in jq python3 curl; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      echo "Error: $cmd is required when installing --with-hooks." >&2
      exit 1
    fi
  done
fi

# Sync-folder warning
case "$CLAUDE_DIR" in
  *Dropbox*|*iCloud*|*"Google Drive"*|*OneDrive*|*"Mobile Documents"*)
    echo "" >&2
    echo "⚠️  WARNING: CLAUDE_CONFIG_DIR appears to be in a synced folder:" >&2
    echo "   $CLAUDE_DIR" >&2
    echo "   The capture-state file lives there. Sync conflicts can cause" >&2
    echo "   duplicate captures or skipped sessions across machines." >&2
    echo "   Consider moving CLAUDE_CONFIG_DIR out of sync." >&2
    echo "" >&2
    sleep 2
    ;;
esac

echo "Installing Nazca Feedback Kit v2.2 into $CLAUDE_DIR ..."
if $WITH_HOOKS; then
  echo "Mode: full (slash + skills + hooks + daily cron)"
else
  echo "Mode: default (slash + skills only — MCP-native, no token)"
fi

# ──────────────────────────────────────────────────────────────────────────────
# 2. Always install slash + skills (MCP-native, no token)
# ──────────────────────────────────────────────────────────────────────────────
mkdir -p "$CLAUDE_DIR/skills" "$CLAUDE_DIR/commands"

# Skills — only the kit's two (don't touch others).
cp -R "$KIT_DIR/skills/capturing-feedback"      "$CLAUDE_DIR/skills/"
cp -R "$KIT_DIR/skills/logging-this-conversation" "$CLAUDE_DIR/skills/"
echo "  ✓ skill: capturing-feedback (proactive friction detection, bilingual)"
echo "  ✓ skill: logging-this-conversation (explicit 'log this' intent)"

# Slash command — just /team-feedback. /summarize-pending is admin-only,
# stays in bin/admin/, NOT installed.
cp "$KIT_DIR/commands/team-feedback.md" "$CLAUDE_DIR/commands/team-feedback.md"
echo "  ✓ command: /team-feedback"

# Remove any v2.0/v2.1 leftovers we don't want around
for stale in summarize-pending.md log-conversation.md; do
  [ -f "$CLAUDE_DIR/commands/$stale" ] && rm "$CLAUDE_DIR/commands/$stale" && echo "  ✓ removed stale command: /${stale%.md}"
done

# ──────────────────────────────────────────────────────────────────────────────
# 3. Hooks + cron (only if --with-hooks)
# ──────────────────────────────────────────────────────────────────────────────
if $WITH_HOOKS; then
  mkdir -p \
    "$CLAUDE_DIR/hooks" \
    "$CLAUDE_DIR/lib" \
    "$CLAUDE_DIR/bin" \
    "$CLAUDE_DIR/notion" \
    "$CLAUDE_DIR/secrets" \
    "$CLAUDE_DIR/logs" \
    "$CLAUDE_DIR/state"

  # 3a. lib (capture, state, notion helpers + python conv extractor)
  cp "$KIT_DIR/lib/feedback-capture.sh"     "$CLAUDE_DIR/lib/feedback-capture.sh"
  cp "$KIT_DIR/lib/state.sh"                "$CLAUDE_DIR/lib/state.sh"
  cp "$KIT_DIR/lib/notion.sh"               "$CLAUDE_DIR/lib/notion.sh"
  cp "$KIT_DIR/lib/conversation-extract.py" "$CLAUDE_DIR/lib/conversation-extract.py"
  chmod +x "$CLAUDE_DIR/lib/feedback-capture.sh" "$CLAUDE_DIR/lib/conversation-extract.py"
  echo "  ✓ lib: feedback-capture.sh, state.sh, notion.sh, conversation-extract.py"

  # 3b. schema.json (validator needs it at runtime)
  cp "$KIT_DIR/notion/schema.json" "$CLAUDE_DIR/notion/schema.json"
  echo "  ✓ schema: notion/schema.json"

  # 3c. SessionEnd hook wrapper (the only hook in v2.2)
  cat > "$CLAUDE_DIR/hooks/feedback-session-end.sh" <<'EOF'
#!/usr/bin/env bash
# feedback-session-end.sh — SessionEnd hook (v2.2 — only hook).
set -euo pipefail
LIB_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/lib"
exec "$LIB_DIR/feedback-capture.sh"
EOF
  chmod +x "$CLAUDE_DIR/hooks/feedback-session-end.sh"
  echo "  ✓ hook: feedback-session-end.sh"

  # Remove legacy v2 wrappers if present
  for stale_hook in feedback-checkpoint.sh feedback-long-session.sh feedback-stop.sh; do
    if [ -f "$CLAUDE_DIR/hooks/$stale_hook" ]; then
      rm "$CLAUDE_DIR/hooks/$stale_hook"
      echo "  ✓ removed legacy hook: $stale_hook"
    fi
  done

  # 3d. cron script
  cp "$KIT_DIR/bin/capture-stale-sessions.sh" "$CLAUDE_DIR/bin/capture-stale-sessions.sh"
  chmod +x "$CLAUDE_DIR/bin/capture-stale-sessions.sh"
  echo "  ✓ cron script: bin/capture-stale-sessions.sh"

  # 3e. Secrets — upgrade-aware
  SECRETS_FILE="$CLAUDE_DIR/secrets/nazca-feedback.env"
  EXISTING_TOKEN=""
  EXISTING_DB=""
  EXISTING_USER=""
  EXISTING_TRANSCRIPT=""
  if [ -f "$SECRETS_FILE" ]; then
    # shellcheck disable=SC1090
    source "$SECRETS_FILE"
    EXISTING_TOKEN="${NAZCA_NOTION_TOKEN:-}"
    EXISTING_DB="${NAZCA_FEEDBACK_DB_ID:-}"
    EXISTING_USER="${NAZCA_FEEDBACK_USER:-}"
    EXISTING_TRANSCRIPT="${NAZCA_FEEDBACK_TRANSCRIPT:-}"
  fi

  echo ""
  if [ -n "$EXISTING_TOKEN" ]; then
    echo "Found existing $SECRETS_FILE — only prompting for missing v2.2 vars."
  else
    echo "Hooks need a Notion integration token (ntn_…) scoped to the Nazca workspace."
    echo "Get one: Notion → Settings → Connections → Develop or manage integrations →"
    echo "         New internal integration in the NAZCA workspace, then share the"
    echo "         Feedback DB with that integration."
    echo ""
  fi

  if [ -z "$EXISTING_TOKEN" ]; then
    read -r -p "  NAZCA_NOTION_TOKEN (starts with ntn_): " TOKEN
  else
    TOKEN="$EXISTING_TOKEN"
  fi
  if [ -z "$EXISTING_DB" ]; then
    read -r -p "  NAZCA_FEEDBACK_DB_ID (data_source_id) [default: e3213e6f-954a-4211-9837-8e1fffe01786]: " DB_ID
    DB_ID="${DB_ID:-e3213e6f-954a-4211-9837-8e1fffe01786}"
  else
    DB_ID="$EXISTING_DB"
  fi
  if [ -z "$EXISTING_USER" ]; then
    DEFAULT_USER="${USER:-unknown}"
    read -r -p "  NAZCA_FEEDBACK_USER (display name) [default: $DEFAULT_USER]: " FB_USER
    FB_USER="${FB_USER:-$DEFAULT_USER}"
  else
    FB_USER="$EXISTING_USER"
  fi
  if [ -z "$EXISTING_TRANSCRIPT" ]; then
    echo ""
    echo "  Transcript capture mode:"
    echo "    full     — conversation-only transcript posted to Notion (recommended)"
    echo "    metadata — only timing + turn count + your typed feedback (no transcript)"
    echo "    off      — hooks + cron don't fire (slash + skills still work)"
    read -r -p "  NAZCA_FEEDBACK_TRANSCRIPT [default: full]: " TRANSCRIPT_MODE
    TRANSCRIPT_MODE="${TRANSCRIPT_MODE:-full}"
    case "$TRANSCRIPT_MODE" in
      full|metadata|off) ;;
      *) echo "  Invalid '$TRANSCRIPT_MODE'; using full." >&2; TRANSCRIPT_MODE="full" ;;
    esac
  else
    TRANSCRIPT_MODE="$EXISTING_TRANSCRIPT"
  fi

  cat > "$SECRETS_FILE" <<EOF
export NAZCA_NOTION_TOKEN="$TOKEN"
export NAZCA_FEEDBACK_DB_ID="$DB_ID"
export NAZCA_FEEDBACK_USER="$FB_USER"
export NAZCA_FEEDBACK_TRANSCRIPT="$TRANSCRIPT_MODE"
EOF
  chmod 600 "$SECRETS_FILE"
  echo "  ✓ wrote $SECRETS_FILE (chmod 600)"

  # 3f. Register notion-nazca MCP server
  if command -v claude >/dev/null 2>&1; then
    if claude mcp list 2>/dev/null | grep -q "^notion-nazca: "; then
      echo "  • notion-nazca MCP server already registered (skipping)"
    else
      claude mcp add notion-nazca --scope user \
        -e NOTION_TOKEN="$TOKEN" \
        -- npx -y @notionhq/notion-mcp-server >/dev/null 2>&1 \
        && echo "  ✓ registered notion-nazca MCP server" \
        || echo "  ! could not register notion-nazca MCP — register manually: claude mcp add notion-nazca --scope user -e NOTION_TOKEN=\$NAZCA_NOTION_TOKEN -- npx -y @notionhq/notion-mcp-server"
    fi
  else
    echo "  ! 'claude' CLI not on PATH — register notion-nazca manually after install"
  fi

  # 3g. Patch settings.json — wire SessionEnd hook only (drop UserPromptSubmit captures)
  SETTINGS_FILE="$CLAUDE_DIR/settings.json"
  [ -f "$SETTINGS_FILE" ] || echo "{}" > "$SETTINGS_FILE"
  cp "$SETTINGS_FILE" "$SETTINGS_FILE.bak.$(date +%Y%m%d%H%M%S)"
  echo "  ✓ backed up settings.json"

  TMP=$(mktemp)
  jq --arg hooks_dir "$CLAUDE_DIR/hooks" '
    .hooks //= {}
    | .hooks.SessionEnd //= []
    | .hooks.UserPromptSubmit //= []
    | .hooks.SessionEnd = (
        (.hooks.SessionEnd | map(select((.hooks[]?.command // "") | test("feedback-(stop|session-end|checkpoint|long-session|capture)") | not)))
        + [{
            "matcher": "*",
            "hooks": [{"type": "command", "command": ($hooks_dir + "/feedback-session-end.sh"), "async": true}]
          }]
      )
    | .hooks.UserPromptSubmit = (
        # Strip any v2 capture wirings (we no longer use UserPromptSubmit for capture).
        (.hooks.UserPromptSubmit | map(select((.hooks[]?.command // "") | test("feedback-(stop|session-end|checkpoint|long-session|capture)") | not)))
      )
    | if ((.hooks.Stop // []) | map(select((.hooks[]?.command // "") | test("feedback-"))) | length) > 0 then
        .hooks.Stop = (.hooks.Stop | map(select((.hooks[]?.command // "") | test("feedback-") | not)))
        | if (.hooks.Stop | length) == 0 then del(.hooks.Stop) else . end
      else . end
  ' "$SETTINGS_FILE" > "$TMP"
  mv "$TMP" "$SETTINGS_FILE"
  echo "  ✓ wired SessionEnd hook in settings.json (v2 UserPromptSubmit captures removed)"

  # 3h. Install daily cron via launchd
  PLIST_DEST="$HOME/Library/LaunchAgents/com.nazca.feedback.daily.plist"
  PLIST_TEMPLATE="$KIT_DIR/launchd/com.nazca.feedback.daily.plist"
  CAPTURE_LOG="$CLAUDE_DIR/logs/feedback-cron.log"

  mkdir -p "$HOME/Library/LaunchAgents" 2>/dev/null || true

  # Substitute placeholders
  sed \
    -e "s|__CAPTURE_SCRIPT__|$CLAUDE_DIR/bin/capture-stale-sessions.sh|g" \
    -e "s|__CRON_LOG__|$CAPTURE_LOG|g" \
    -e "s|__CLAUDE_CONFIG_DIR__|$CLAUDE_DIR|g" \
    "$PLIST_TEMPLATE" > "$PLIST_DEST"

  # Reload (unload + load) — harmless if not loaded yet
  launchctl unload "$PLIST_DEST" 2>/dev/null || true
  if launchctl load "$PLIST_DEST" 2>/dev/null; then
    echo "  ✓ launchd: com.nazca.feedback.daily loaded (fires daily at 4am)"
  else
    echo "  ! launchd load failed — load manually: launchctl load $PLIST_DEST"
  fi

  # 3i. Run schema setup (idempotent — PATCHes Notion DB)
  echo ""
  echo "Running setup-notion-db.sh against the live Notion DB..."
  if NAZCA_NOTION_TOKEN="$TOKEN" bash "$KIT_DIR/bin/setup-notion-db.sh" 2>&1; then
    echo "  ✓ Notion schema verified"
  else
    echo "  ✗ setup-notion-db.sh failed — aborting install before integration tests" >&2
    exit 2
  fi

  # 3j. Run tracer suite — validates every integration surface end-to-end
  # against real infrastructure. Fails LOUDLY here so install never silently
  # ships a broken integration (auth, schema, schedule, hook, format).
  echo ""
  echo "Running tracer suite (real-infrastructure integration tests)..."
  if bash "$KIT_DIR/tests/tracers/00-run-all.sh" 2>&1 | sed 's/^/  /'; then
    echo "  ✓ all tracers passed — integration surfaces verified"
  else
    echo "" >&2
    echo "  ✗ TRACER SUITE FAILED — install aborting." >&2
    echo "  An integration surface is broken (auth, schema, schedule, hook, format)." >&2
    echo "  Read the failed tracer output above. Fix the underlying issue, then re-run install." >&2
    echo "  Manual checks for surfaces bash can't test: see $KIT_DIR/tests/tracers/MANUAL-CHECKS.md" >&2
    exit 3
  fi
fi

# ──────────────────────────────────────────────────────────────────────────────
# 4. Done — summary
# ──────────────────────────────────────────────────────────────────────────────
echo ""
echo "──────────────────────────────────────────────────────────────────────────"
echo "Installed (v2.2)."
echo ""
echo "What's now active:"
echo "  • Voluntary:  /team-feedback — structured 3-question feedback to Nazca"
echo "  • Proactive:  capturing-feedback skill — offers when friction detected"
echo "  • On-demand:  logging-this-conversation skill — say 'log this conversation' (or 'record this')"
if $WITH_HOOKS; then
  echo "  • Auto:       session-end hook — captures conversation-only transcript on Claude Code exit"
  echo "  • Auto:       daily 4am cron — captures any sessions that didn't end via Ctrl+C in last 24h"
  echo ""
  echo "  Transcript mode: $TRANSCRIPT_MODE"
  echo "  Edit $SECRETS_FILE to change (full|metadata|off)."
fi
echo ""
echo "Prereq for slash + skills: a Notion MCP server reaching the Nazca workspace."
if $WITH_HOOKS; then
  echo "  notion-nazca server (token-backed) is installed — that covers it."
else
  echo "  Run /mcp in Claude Code, connect Notion (claude.ai connector), make sure"
  echo "  it's connected to the Nazca workspace."
fi
echo ""
if $WITH_HOOKS; then
  echo "Hook logs: $CLAUDE_DIR/logs/feedback-hook.log"
  echo "Cron logs: $CAPTURE_LOG"
  echo "Secrets:   $SECRETS_FILE"
  echo "State:     $CLAUDE_DIR/state/feedback-capture.json"
  echo ""
  echo "To opt out: NAZCA_FEEDBACK_TRANSCRIPT=off in secrets file."
  echo "To uninstall cron: launchctl unload $PLIST_DEST && rm $PLIST_DEST"
else
  echo "Add hooks + cron later: ./install.sh --with-hooks"
fi
echo ""
echo "Restart Claude Code so it picks up the new commands + skills."
echo "──────────────────────────────────────────────────────────────────────────"
