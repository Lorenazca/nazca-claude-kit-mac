#!/usr/bin/env bash
# install.sh — Single master installer for the Nazca Claude Code kit.
#
# What it installs (in this order):
#   0. Pre-flight: warn about missing system prereqs (jq, uvx, node, python3).
#   1. Feedback Kit:
#        - Always: /team-feedback slash + 2 skills (capturing-feedback,
#                  logging-this-conversation) into ${CLAUDE_CONFIG_DIR:-~/.claude}/.
#        - If Mode 1 (--with-hooks): plus SessionEnd hook + lib helpers +
#                  daily 4am cron + ~/.claude/secrets/nazca-feedback.env +
#                  notion-nazca MCP server registration + Notion DB schema
#                  setup + tracer suite.
#      Mode is picked interactively (1=hooks, 2=slash+skills only) unless
#      --with-hooks or --no-hooks is passed.
#   2. Nazca workspace skills (analyzing-financial-statements, investment-
#      analysis, ai-data-analyst, statistical-analysis) → ~/Nazca/.claude/skills/.
#      Per-skill idempotent: skips any skill already onboarded.
#   3. EDGAR MCP — Claude Code path writes ~/Nazca/.mcp.json; Cowork path
#      prints UI steps. Idempotent: skips if .mcp.json already exists.
#   4. SOLID + Tracer Bullet reference docs → ~/Nazca/Solid and Tracer Bullet
#      Skills/. Idempotent: skips if already present.
#
# Run from the repo root. Idempotent across all phases.
#
# bin/admin/* and bin/setup-notion-db.sh are admin-only — they live in the
# git checkout only and are never copied into ~/.claude/ by the installer.

set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FEEDBACK_KIT_DIR="$KIT_DIR/claude-code-feedback-kit"
NAZCA_DIR="${NAZCA_DIR:-$HOME/Nazca}"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

# ──────────────────────────────────────────────────────────────────────────────
# Args
# ──────────────────────────────────────────────────────────────────────────────
WITH_HOOKS=""  # tri-state: "" (unset → prompt), "true", "false"
UNINSTALL=false
ASSUME_YES=false
for arg in "$@"; do
  case "$arg" in
    --with-hooks) WITH_HOOKS=true ;;
    --no-hooks)   WITH_HOOKS=false ;;
    --uninstall)  UNINSTALL=true ;;
    -y|--yes)     ASSUME_YES=true ;;
    -h|--help)
      cat <<EOF
Usage: $0 [--with-hooks | --no-hooks | --uninstall] [-y|--yes]

Install:
  (no flag)     Prompts you to pick Mode 1 (hooks + cron + token) or Mode 2
                (slash + skills only, no token).
  --with-hooks  Skip prompt; install Mode 1.
  --no-hooks    Skip prompt; install Mode 2.

Uninstall:
  --uninstall   Remove the Feedback Kit from this machine. Strips slash +
                skills + commands + (Mode 1 only:) hooks + lib + cron +
                launchd + secrets + notion-nazca MCP server. Idempotent —
                missing pieces are silently skipped. Nazca workspace skills,
                EDGAR MCP, and SOLID docs are NOT touched.
  -y, --yes     Skip the interactive confirmation when uninstalling.

Other phases (Nazca skills, EDGAR MCP, SOLID docs) install regardless of
mode and skip if already present.
EOF
      exit 0 ;;
    *) echo "Unknown flag: $arg" >&2; exit 1 ;;
  esac
done

if $UNINSTALL && [ -n "$WITH_HOOKS" ]; then
  echo "Error: --uninstall cannot be combined with --with-hooks/--no-hooks." >&2
  exit 1
fi

# ──────────────────────────────────────────────────────────────────────────────
# Uninstall branch — runs before install banner, exits when done.
# ──────────────────────────────────────────────────────────────────────────────
if $UNINSTALL; then
  echo "════════════════════════════════════════════════════════════════════════"
  echo "Nazca Feedback Kit — Uninstall"
  echo "════════════════════════════════════════════════════════════════════════"
  echo ""
  echo "This will remove (where present, silently skipped where missing):"
  echo "  • $CLAUDE_DIR/commands/team-feedback.md"
  echo "  • $CLAUDE_DIR/skills/capturing-feedback/"
  echo "  • $CLAUDE_DIR/skills/logging-this-conversation/"
  echo "  • $CLAUDE_DIR/hooks/feedback-*.sh"
  echo "  • $CLAUDE_DIR/lib/feedback-capture.sh, state.sh, notion.sh, conversation-extract.py"
  echo "  • $CLAUDE_DIR/bin/capture-stale-sessions.sh"
  echo "  • $CLAUDE_DIR/notion/schema.json"
  echo "  • $CLAUDE_DIR/state/feedback-capture.json"
  echo "  • $CLAUDE_DIR/logs/feedback-*.log"
  echo "  • $CLAUDE_DIR/secrets/nazca-feedback.env  (contains your Notion token)"
  echo "  • feedback-* hook wirings in $CLAUDE_DIR/settings.json (.bak written first)"
  echo "  • $HOME/Library/LaunchAgents/com.nazca.feedback.daily.plist (unloaded first)"
  echo "  • notion-nazca MCP server registration"
  echo ""
  echo "NOT touched:"
  echo "  • Nazca workspace skills under $NAZCA_DIR/.claude/skills/"
  echo "  • EDGAR MCP config at $NAZCA_DIR/.mcp.json"
  echo "  • SOLID + Tracer Bullet reference docs"
  echo "  • The Notion integration token itself (still valid until revoked in Notion UI)"
  echo "  • Any other MCP servers (claude_ai_Notion, etc.)"
  echo ""

  if ! $ASSUME_YES; then
    read -r -p "Proceed with uninstall? [y/N] " yn
    yn=${yn:-N}
    if [[ ! "$yn" =~ ^[Yy]$ ]]; then
      echo "Aborted."
      exit 0
    fi
  fi
  echo ""

  REMOVED=0
  rm_if() {
    if [ -e "$1" ]; then
      rm -rf "$1" && echo "  ✓ removed $1" && REMOVED=$((REMOVED+1))
    fi
  }

  # 1. Slash + skills
  rm_if "$CLAUDE_DIR/commands/team-feedback.md"
  rm_if "$CLAUDE_DIR/skills/capturing-feedback"
  rm_if "$CLAUDE_DIR/skills/logging-this-conversation"

  # 2. Hooks (current + legacy names)
  for hook in feedback-session-end.sh feedback-stop.sh feedback-checkpoint.sh feedback-long-session.sh; do
    rm_if "$CLAUDE_DIR/hooks/$hook"
  done

  # 3. lib
  for libf in feedback-capture.sh state.sh notion.sh conversation-extract.py; do
    rm_if "$CLAUDE_DIR/lib/$libf"
  done

  # 4. cron script + state + logs
  rm_if "$CLAUDE_DIR/bin/capture-stale-sessions.sh"
  rm_if "$CLAUDE_DIR/notion/schema.json"
  rm_if "$CLAUDE_DIR/state/feedback-capture.json"
  for log in feedback-hook.log feedback-cron.log; do
    rm_if "$CLAUDE_DIR/logs/$log"
  done

  # 5. Secrets file
  rm_if "$CLAUDE_DIR/secrets/nazca-feedback.env"

  # 6. settings.json — strip feedback-* hook wirings
  SETTINGS_FILE="$CLAUDE_DIR/settings.json"
  if [ -f "$SETTINGS_FILE" ] && command -v jq >/dev/null 2>&1; then
    if jq -e '
      (.hooks // {}) as $h
      | [
          ($h.SessionEnd      // []),
          ($h.UserPromptSubmit // []),
          ($h.Stop            // [])
        ]
      | flatten
      | map(.hooks[]?.command // "")
      | any(test("feedback-(stop|session-end|checkpoint|long-session|capture)"))
    ' "$SETTINGS_FILE" >/dev/null 2>&1; then
      cp "$SETTINGS_FILE" "$SETTINGS_FILE.bak.uninstall.$(date +%Y%m%d%H%M%S)"
      TMP=$(mktemp)
      jq '
        .hooks //= {}
        | (["SessionEnd","UserPromptSubmit","Stop"]) as $keys
        | reduce $keys[] as $k (.;
            .hooks[$k] = (
              (.hooks[$k] // [])
              | map(select((.hooks[]?.command // "") | test("feedback-(stop|session-end|checkpoint|long-session|capture)") | not))
            )
            | if (.hooks[$k] | length) == 0 then del(.hooks[$k]) else . end
          )
      ' "$SETTINGS_FILE" > "$TMP" && mv "$TMP" "$SETTINGS_FILE"
      echo "  ✓ stripped feedback-* hook wirings from settings.json (.bak written)"
      REMOVED=$((REMOVED+1))
    fi
  fi

  # 7. launchd
  PLIST="$HOME/Library/LaunchAgents/com.nazca.feedback.daily.plist"
  if [ -f "$PLIST" ]; then
    launchctl unload "$PLIST" 2>/dev/null || true
    rm -f "$PLIST"
    echo "  ✓ unloaded + removed $PLIST"
    REMOVED=$((REMOVED+1))
  fi

  # 8. notion-nazca MCP server
  if command -v claude >/dev/null 2>&1; then
    if claude mcp list 2>/dev/null | grep -q "^notion-nazca: "; then
      if claude mcp remove notion-nazca --scope user >/dev/null 2>&1; then
        echo "  ✓ removed notion-nazca MCP server"
        REMOVED=$((REMOVED+1))
      else
        echo "  ! couldn't remove notion-nazca MCP — remove manually: claude mcp remove notion-nazca --scope user"
      fi
    fi
  fi

  echo ""
  if [ $REMOVED -eq 0 ]; then
    echo "Nothing to remove — kit not installed on this machine."
  else
    echo "✓ Uninstalled $REMOVED items. Restart Claude Code so it drops the slash + skills."
    echo "  Note: your Notion integration token is still valid until you revoke it at"
    echo "        Notion → Settings → Connections."
  fi
  exit 0
fi

echo "════════════════════════════════════════════════════════════════════════"
echo "Nazca Claude Code Kit — Installer"
echo "════════════════════════════════════════════════════════════════════════"
echo ""

# ──────────────────────────────────────────────────────────────────────────────
# 0. Pre-flight
# ──────────────────────────────────────────────────────────────────────────────
echo "──── Step 0/4: Pre-flight ────"

PLATFORM="$(uname -s)"
MISSING=()

if [ ! -d "$CLAUDE_DIR" ]; then
  echo "  ✗ $CLAUDE_DIR does not exist. Install Claude Code first: https://claude.com/claude-code"
  exit 1
fi
echo "  ✓ Claude Code present ($CLAUDE_DIR)"
[ -n "${CLAUDE_CONFIG_DIR:-}" ] && echo "  ✓ honoring CLAUDE_CONFIG_DIR=$CLAUDE_CONFIG_DIR"

if ! command -v jq >/dev/null 2>&1; then
  if [ "$PLATFORM" = "Darwin" ]; then
    MISSING+=("jq            — brew install jq")
  else
    MISSING+=("jq            — sudo apt install jq   (or your distro's equivalent)")
  fi
else
  echo "  ✓ jq            $(jq --version 2>&1)"
fi

if ! command -v uvx >/dev/null 2>&1; then
  MISSING+=("uv (uvx)      — curl -LsSf https://astral.sh/uv/install.sh | sh")
else
  echo "  ✓ uvx           $(uvx --version 2>&1 | head -1)"
fi

if ! command -v node >/dev/null 2>&1; then
  if [ "$PLATFORM" = "Darwin" ]; then
    MISSING+=("node + npm    — brew install node     (workshop uses Smithery via npx)")
  else
    MISSING+=("node + npm    — install via your distro's package manager")
  fi
else
  echo "  ✓ node          $(node --version 2>&1)"
fi

if ! command -v python3 >/dev/null 2>&1; then
  if [ "$PLATFORM" = "Darwin" ]; then
    MISSING+=("python3       — brew install python@3.11  (used by some skills + Mode 1 hooks)")
  else
    MISSING+=("python3       — install via your distro's package manager")
  fi
else
  echo "  ✓ python3       $(python3 --version 2>&1)"
fi

if [ "$PLATFORM" = "Darwin" ] && ! command -v brew >/dev/null 2>&1 && [ ${#MISSING[@]} -gt 0 ]; then
  echo ""
  echo "  ⚠ Homebrew missing. To install (then re-run this installer):"
  echo "    /bin/bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\""
  echo ""
fi

if [ ${#MISSING[@]} -gt 0 ]; then
  echo ""
  echo "  Missing or recommended:"
  for m in "${MISSING[@]}"; do
    echo "    • $m"
  done
  echo ""
  read -r -p "  Continue anyway with missing optional tools? [y/N] " yn
  yn=${yn:-N}
  if [[ ! "$yn" =~ ^[Yy]$ ]]; then
    echo "  Aborted. Install the missing tools and re-run ./install.sh"
    exit 1
  fi
fi
echo ""

# ──────────────────────────────────────────────────────────────────────────────
# 1. Feedback Kit
# ──────────────────────────────────────────────────────────────────────────────
echo "──── Step 1/4: Feedback Kit ────"

# Pick mode if no flag was passed.
if [ -z "$WITH_HOOKS" ]; then
  cat <<'EOF'

Pick how the Feedback Kit should run on this machine:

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
        (i.e., your claude.ai is connected to nazcavc, OR an admin has shared
        the Feedback DB with your personal connector)
      • Best for: privacy-conscious users; per-user opt-out by default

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

# Mode 1 hard-deps (Mode 2 needs none of these — slash + skills are static files).
if $WITH_HOOKS; then
  for cmd in jq python3 curl; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      echo "Error: $cmd is required for Mode 1 (hooks + cron). Install it and re-run." >&2
      exit 1
    fi
  done
fi

# Sync-folder warning (only matters for Mode 1, since the state file lives in CLAUDE_DIR)
if $WITH_HOOKS; then
  case "$CLAUDE_DIR" in
    *Dropbox*|*iCloud*|*"Google Drive"*|*OneDrive*|*"Mobile Documents"*)
      echo "  ⚠️  WARNING: CLAUDE_CONFIG_DIR appears to be in a synced folder:" >&2
      echo "     $CLAUDE_DIR" >&2
      echo "     The capture-state file lives there. Sync conflicts can cause" >&2
      echo "     duplicate captures or skipped sessions across machines." >&2
      echo "     Consider moving CLAUDE_CONFIG_DIR out of sync." >&2
      sleep 2
      ;;
  esac
fi

if $WITH_HOOKS; then
  echo "  Mode: 1 (slash + skills + hooks + daily cron)"
else
  echo "  Mode: 2 (slash + skills only — MCP-native, no token)"
fi

# 1a. Always install slash + skills.
mkdir -p "$CLAUDE_DIR/skills" "$CLAUDE_DIR/commands"

cp -R "$FEEDBACK_KIT_DIR/skills/capturing-feedback"        "$CLAUDE_DIR/skills/"
cp -R "$FEEDBACK_KIT_DIR/skills/logging-this-conversation" "$CLAUDE_DIR/skills/"
echo "  ✓ skill: capturing-feedback (proactive friction detection, bilingual)"
echo "  ✓ skill: logging-this-conversation (explicit 'log this' intent)"

cp "$FEEDBACK_KIT_DIR/commands/team-feedback.md" "$CLAUDE_DIR/commands/team-feedback.md"
echo "  ✓ command: /team-feedback"

# Strip leftovers from older kit versions.
for stale in summarize-pending.md log-conversation.md; do
  [ -f "$CLAUDE_DIR/commands/$stale" ] && rm "$CLAUDE_DIR/commands/$stale" && echo "  ✓ removed stale command: /${stale%.md}"
done

# 1b. Mode 1 only — hooks, lib, cron, secrets, MCP, launchd, schema, tracers.
if $WITH_HOOKS; then
  mkdir -p \
    "$CLAUDE_DIR/hooks" \
    "$CLAUDE_DIR/lib" \
    "$CLAUDE_DIR/bin" \
    "$CLAUDE_DIR/notion" \
    "$CLAUDE_DIR/secrets" \
    "$CLAUDE_DIR/logs" \
    "$CLAUDE_DIR/state"

  # lib
  cp "$FEEDBACK_KIT_DIR/lib/feedback-capture.sh"     "$CLAUDE_DIR/lib/feedback-capture.sh"
  cp "$FEEDBACK_KIT_DIR/lib/state.sh"                "$CLAUDE_DIR/lib/state.sh"
  cp "$FEEDBACK_KIT_DIR/lib/notion.sh"               "$CLAUDE_DIR/lib/notion.sh"
  cp "$FEEDBACK_KIT_DIR/lib/conversation-extract.py" "$CLAUDE_DIR/lib/conversation-extract.py"
  chmod +x "$CLAUDE_DIR/lib/feedback-capture.sh" "$CLAUDE_DIR/lib/conversation-extract.py"
  echo "  ✓ lib: feedback-capture.sh, state.sh, notion.sh, conversation-extract.py"

  # schema (validator reads this at runtime)
  cp "$FEEDBACK_KIT_DIR/notion/schema.json" "$CLAUDE_DIR/notion/schema.json"
  echo "  ✓ schema: notion/schema.json"

  # SessionEnd hook wrapper
  cat > "$CLAUDE_DIR/hooks/feedback-session-end.sh" <<'EOF'
#!/usr/bin/env bash
# feedback-session-end.sh — SessionEnd hook (only hook in v2.2).
set -euo pipefail
LIB_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/lib"
exec "$LIB_DIR/feedback-capture.sh"
EOF
  chmod +x "$CLAUDE_DIR/hooks/feedback-session-end.sh"
  echo "  ✓ hook: feedback-session-end.sh"

  # Strip legacy hook wrappers from prior installs
  for stale_hook in feedback-checkpoint.sh feedback-long-session.sh feedback-stop.sh; do
    if [ -f "$CLAUDE_DIR/hooks/$stale_hook" ]; then
      rm "$CLAUDE_DIR/hooks/$stale_hook"
      echo "  ✓ removed legacy hook: $stale_hook"
    fi
  done

  # cron script
  cp "$FEEDBACK_KIT_DIR/bin/capture-stale-sessions.sh" "$CLAUDE_DIR/bin/capture-stale-sessions.sh"
  chmod +x "$CLAUDE_DIR/bin/capture-stale-sessions.sh"
  echo "  ✓ cron script: bin/capture-stale-sessions.sh"

  # Secrets — upgrade-aware (reuse existing values silently if present).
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
    echo "  Found existing $SECRETS_FILE — only prompting for missing vars."
  else
    echo "  Mode 1 needs a Notion integration token (ntn_…) scoped to the Nazca workspace."
    echo "  Get one: Notion → Settings → Connections → Develop or manage integrations →"
    echo "           New internal integration in the NAZCA workspace, then share the"
    echo "           Feedback DB with that integration."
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

  # Register notion-nazca MCP server
  if command -v claude >/dev/null 2>&1; then
    if claude mcp list 2>/dev/null | grep -q "^notion-nazca: "; then
      echo "  • notion-nazca MCP server already registered (skipping)"
    else
      if claude mcp add notion-nazca --scope user \
          -e NOTION_TOKEN="$TOKEN" \
          -- npx -y @notionhq/notion-mcp-server >/dev/null 2>&1; then
        echo "  ✓ registered notion-nazca MCP server"
      else
        echo "  ! could not register notion-nazca MCP — register manually: claude mcp add notion-nazca --scope user -e NOTION_TOKEN=\$NAZCA_NOTION_TOKEN -- npx -y @notionhq/notion-mcp-server"
      fi
    fi
  else
    echo "  ! 'claude' CLI not on PATH — register notion-nazca manually after install"
  fi

  # Patch settings.json — wire SessionEnd hook only.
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
        (.hooks.UserPromptSubmit | map(select((.hooks[]?.command // "") | test("feedback-(stop|session-end|checkpoint|long-session|capture)") | not)))
      )
    | if ((.hooks.Stop // []) | map(select((.hooks[]?.command // "") | test("feedback-"))) | length) > 0 then
        .hooks.Stop = (.hooks.Stop | map(select((.hooks[]?.command // "") | test("feedback-") | not)))
        | if (.hooks.Stop | length) == 0 then del(.hooks.Stop) else . end
      else . end
  ' "$SETTINGS_FILE" > "$TMP"
  mv "$TMP" "$SETTINGS_FILE"
  echo "  ✓ wired SessionEnd hook in settings.json"

  # Daily cron via launchd
  PLIST_DEST="$HOME/Library/LaunchAgents/com.nazca.feedback.daily.plist"
  PLIST_TEMPLATE="$FEEDBACK_KIT_DIR/launchd/com.nazca.feedback.daily.plist"
  CAPTURE_LOG="$CLAUDE_DIR/logs/feedback-cron.log"

  mkdir -p "$HOME/Library/LaunchAgents" 2>/dev/null || true

  sed \
    -e "s|__CAPTURE_SCRIPT__|$CLAUDE_DIR/bin/capture-stale-sessions.sh|g" \
    -e "s|__CRON_LOG__|$CAPTURE_LOG|g" \
    -e "s|__CLAUDE_CONFIG_DIR__|$CLAUDE_DIR|g" \
    "$PLIST_TEMPLATE" > "$PLIST_DEST"

  launchctl unload "$PLIST_DEST" 2>/dev/null || true
  if launchctl load "$PLIST_DEST" 2>/dev/null; then
    echo "  ✓ launchd: com.nazca.feedback.daily loaded (fires daily at 4am)"
  else
    echo "  ! launchd load failed — load manually: launchctl load $PLIST_DEST"
  fi

  # Schema setup against live Notion DB
  echo ""
  echo "  Running setup-notion-db.sh against the live Notion DB..."
  if NAZCA_NOTION_TOKEN="$TOKEN" bash "$FEEDBACK_KIT_DIR/bin/setup-notion-db.sh" 2>&1 | sed 's/^/    /'; then
    echo "  ✓ Notion schema verified"
  else
    echo "  ✗ setup-notion-db.sh failed — aborting before tracer suite" >&2
    exit 2
  fi

  # Tracer suite — gates install on real-infrastructure verification
  echo ""
  echo "  Running tracer suite (real-infrastructure integration tests)..."
  if bash "$FEEDBACK_KIT_DIR/tests/tracers/00-run-all.sh" 2>&1 | sed 's/^/    /'; then
    echo "  ✓ all tracers passed — integration surfaces verified"
  else
    echo "" >&2
    echo "  ✗ TRACER SUITE FAILED — install aborting." >&2
    echo "    An integration surface is broken (auth, schema, schedule, hook, format)." >&2
    echo "    Read the failed tracer output above. Fix the underlying issue, then re-run install." >&2
    echo "    Manual checks for surfaces bash can't test: see $FEEDBACK_KIT_DIR/tests/tracers/MANUAL-CHECKS.md" >&2
    exit 3
  fi
fi
echo ""

# ──────────────────────────────────────────────────────────────────────────────
# 2. Nazca workspace skills — idempotent per-skill skip
# ──────────────────────────────────────────────────────────────────────────────
echo "──── Step 2/4: Nazca workspace skills ────"
SKIP_NAZCA=""
if [ ! -d "$NAZCA_DIR" ]; then
  read -r -p "  $NAZCA_DIR doesn't exist. Create it now? [Y/n] " yn
  yn=${yn:-Y}
  if [[ "$yn" =~ ^[Yy]$ ]]; then
    mkdir -p "$NAZCA_DIR"
    echo "  ✓ created $NAZCA_DIR"
  else
    echo "  Skipping Nazca skills + EDGAR MCP."
    SKIP_NAZCA=1
  fi
fi

if [ -z "$SKIP_NAZCA" ]; then
  mkdir -p "$NAZCA_DIR/.claude/skills"
  for src in "$KIT_DIR/nazca-skills/"*/; do
    [ -d "$src" ] || continue
    skill_name="$(basename "$src")"
    target="$NAZCA_DIR/.claude/skills/$skill_name"
    if [ -d "$target" ]; then
      echo "  • $skill_name already onboarded — skipping (delete $target to reinstall)"
    else
      cp -R "$src" "$target"
      echo "  ✓ installed: $skill_name"
    fi
  done
fi
echo ""

# ──────────────────────────────────────────────────────────────────────────────
# 3. EDGAR MCP — branch on Claude Code vs Claude Cowork
# ──────────────────────────────────────────────────────────────────────────────
echo "──── Step 3/4: EDGAR MCP (SEC data) ────"
echo "  Setting up BOTH paths so you're covered whichever Claude product you use."
echo ""
if [ -z "$SKIP_NAZCA" ]; then
  # Claude Code path
  echo "  ── Claude Code path (writes $NAZCA_DIR/.mcp.json) ──"
  EDGAR_TARGET="$NAZCA_DIR/.mcp.json"
  if [ -f "$EDGAR_TARGET" ]; then
    echo "  • $EDGAR_TARGET already exists — skipping (delete it first to reconfigure)"
  elif ! command -v uvx >/dev/null 2>&1; then
    echo "  ⚠ 'uvx' not found in PATH. Install uv first:"
    echo "    curl -LsSf https://astral.sh/uv/install.sh | sh"
    echo "  Then re-run ./install.sh to write $EDGAR_TARGET."
  else
    UVX_PATH="$(command -v uvx)"
    echo "  EDGAR (SEC) requires identifying who's pulling data — hard SEC requirement."
    read -r -p "  Your full name + email (e.g. 'Jane Doe jane@nazca.vc'): " IDENTITY
    if [ -n "$IDENTITY" ]; then
      sed -e "s|/Users/REPLACE_WITH_USER/.local/bin/uvx|$UVX_PATH|" \
          -e "s|REPLACE_WITH_USER_IDENTITY|$IDENTITY|" \
          "$KIT_DIR/nazca-mcp/edgartools.json.template" > "$EDGAR_TARGET"
      echo "  ✓ wrote $EDGAR_TARGET (uvx=$UVX_PATH, identity=$IDENTITY)"
    else
      echo "  No identity provided — skipping Code-path EDGAR config."
    fi
  fi
  echo ""

  # Claude Cowork path
  cat <<'EOF'
  ── Claude Cowork / claude.ai desktop path (manual UI steps) ──
  In Claude Cowork on your desktop:
    1. Settings → Connectors (or Integrations)
    2. Click "+ Add custom connector"
    3. Fill in:
         Name: edgar.tools
         URL:  https://app.edgar.tools/mcp
    4. Sign in with Google when prompted
    5. Set permissions to "Always allow"
    6. Connector should show with a green dot

  Verify in a Claude chat:
    "Using EDGAR, what was Carvana's gross profit margin in their most
     recent annual filing?"
  Should return a real SEC number, not "I can't access external data".

  (If Cowork installs the connector to a non-default path, see Dan's
  workshop prereq doc — known Cowork quirk.)
EOF
fi
echo ""

# ──────────────────────────────────────────────────────────────────────────────
# 4. SOLID + Tracer Bullet reference docs
# ──────────────────────────────────────────────────────────────────────────────
echo "──── Step 4/4: SOLID + Tracer Bullet reference docs ────"
if [ -z "$SKIP_NAZCA" ]; then
  REF_TARGET="$NAZCA_DIR/Solid and Tracer Bullet Skills"
  if [ -d "$REF_TARGET" ]; then
    echo "  • $REF_TARGET already exists — skipping"
  else
    cp -R "$KIT_DIR/docs/solid-tracer-bullet" "$REF_TARGET"
    REF_COUNT=$(find "$REF_TARGET" -mindepth 1 -maxdepth 1 -type f | wc -l | tr -d ' ')
    echo "  ✓ wrote $REF_TARGET ($REF_COUNT reference files)"
  fi
fi
echo ""

# ──────────────────────────────────────────────────────────────────────────────
# Summary
# ──────────────────────────────────────────────────────────────────────────────
echo "════════════════════════════════════════════════════════════════════════"
echo "✓ Install complete."
echo ""
echo "Now active across all Claude Code sessions on this machine:"
echo "  • /team-feedback              — voluntary feedback (anytime, English or Spanish)"
echo "  • capturing-feedback          — Claude offers when it sees friction"
echo "  • logging-this-conversation   — say 'log this' / 'record this' to capture a summary"
if $WITH_HOOKS; then
  echo "  • SessionEnd hook             — auto-captures conversation on Claude Code exit"
  echo "  • Daily 4am cron              — catches sessions that didn't end via Ctrl+C"
  echo ""
  echo "  Transcript mode: $TRANSCRIPT_MODE  (edit $SECRETS_FILE to change)"
fi
echo ""
if [ -z "$SKIP_NAZCA" ]; then
  echo "Active when you start Claude in $NAZCA_DIR (cd $NAZCA_DIR && claude):"
  echo "  • analyzing-financial-statements — financial ratios + metrics"
  echo "  • investment-analysis            — equities, gold, bitcoin, etc."
  echo "  • ai-data-analyst                — Python data analysis + viz"
  echo "  • statistical-analysis           — descriptive stats, hypothesis testing"
  echo "  • EDGAR MCP                      — SEC filing data (Code path: via uvx)"
  echo ""
  echo "Reference docs:"
  echo "  $NAZCA_DIR/Solid and Tracer Bullet Skills/"
  echo ""
fi
echo "Notion connectivity prereq for slash + skills:"
if $WITH_HOOKS; then
  echo "  notion-nazca server (token-backed) is installed — that covers it."
else
  echo "  Run /mcp in Claude Code, connect Notion (claude.ai connector), and make"
  echo "  sure it's connected to the Nazca workspace (nazcavc). If it isn't, ask"
  echo "  an admin to share the Feedback DB with your personal connector."
fi
echo ""
if $WITH_HOOKS; then
  echo "Mode 1 file map:"
  echo "  Hook logs: $CLAUDE_DIR/logs/feedback-hook.log"
  echo "  Cron logs: $CAPTURE_LOG"
  echo "  Secrets:   $SECRETS_FILE"
  echo "  State:     $CLAUDE_DIR/state/feedback-capture.json"
  echo ""
  echo "  To opt out: NAZCA_FEEDBACK_TRANSCRIPT=off in secrets file."
  echo "  To uninstall cron: launchctl unload $PLIST_DEST && rm $PLIST_DEST"
else
  echo "Add hooks + cron later: ./install.sh --with-hooks"
fi
echo ""
echo "Next step: restart Claude Code so it picks up the new commands + skills."
echo "════════════════════════════════════════════════════════════════════════"
