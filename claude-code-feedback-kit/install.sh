#!/usr/bin/env bash
# install.sh — Install the Claude Code Feedback Kit into ~/.claude/
#
# Default mode (no flags): installs the slash command + proactive skill only.
#   These use MCP via your claude.ai Notion connector — no token needed.
#
# With --with-hooks: also installs the auto Stop hook and every-10-turns
#   checkpoint hook, prompts for a Notion integration token (ntn_…), and
#   wires both into ~/.claude/settings.json. Hooks need the token because
#   they run as shell processes outside Claude Code and can't use MCP.
#
# Run from the kit directory. Idempotent: safe to re-run.

set -euo pipefail

WITH_HOOKS=false
for arg in "$@"; do
  case "$arg" in
    --with-hooks) WITH_HOOKS=true ;;
    -h|--help)
      echo "Usage: $0 [--with-hooks]"
      echo "  default       install slash + skill (MCP-native, no token)"
      echo "  --with-hooks  also install auto-Stop + every-10-turns hooks (requires token)"
      exit 0
      ;;
    *) echo "Unknown flag: $arg" >&2; exit 1 ;;
  esac
done

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Honor CLAUDE_CONFIG_DIR (some users — multi-workspace profiles — point
# Claude Code at a non-default config dir). Fall back to ~/.claude.
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"

# ──────────────────────────────────────────────────────────────────────────────
# 1. Sanity checks
# ──────────────────────────────────────────────────────────────────────────────
if [ ! -d "$CLAUDE_DIR" ]; then
  echo "Error: $CLAUDE_DIR does not exist. Install Claude Code first."
  exit 1
fi

if $WITH_HOOKS && ! command -v jq >/dev/null 2>&1; then
  echo "Error: jq is required when installing with --with-hooks. Install with: brew install jq"
  exit 1
fi

echo "Installing Claude Code Feedback Kit into $CLAUDE_DIR ..."
if $WITH_HOOKS; then
  echo "Mode: full (slash + skill + hooks)"
else
  echo "Mode: default (slash + skill only — MCP-native, no token)"
fi

# ──────────────────────────────────────────────────────────────────────────────
# 2. Always install slash + skill (MCP-native, no token)
# ──────────────────────────────────────────────────────────────────────────────
mkdir -p "$CLAUDE_DIR/skills" "$CLAUDE_DIR/commands"

cp -R "$KIT_DIR/skills/capturing-feedback" "$CLAUDE_DIR/skills/"
echo "  ✓ skill: capturing-feedback (proactive friction detection, bilingual)"

cp "$KIT_DIR/commands/team-feedback.md" "$CLAUDE_DIR/commands/team-feedback.md"
echo "  ✓ command: /team-feedback"

# ──────────────────────────────────────────────────────────────────────────────
# 3. Hooks (only if --with-hooks)
# ──────────────────────────────────────────────────────────────────────────────
if $WITH_HOOKS; then
  mkdir -p "$CLAUDE_DIR/hooks" "$CLAUDE_DIR/secrets" "$CLAUDE_DIR/logs" "$CLAUDE_DIR/state"

  cp "$KIT_DIR/hooks/feedback-stop.sh"       "$CLAUDE_DIR/hooks/feedback-stop.sh"
  cp "$KIT_DIR/hooks/feedback-checkpoint.sh" "$CLAUDE_DIR/hooks/feedback-checkpoint.sh"
  chmod +x "$CLAUDE_DIR/hooks/feedback-stop.sh" "$CLAUDE_DIR/hooks/feedback-checkpoint.sh"
  echo "  ✓ hooks: feedback-stop.sh, feedback-checkpoint.sh"

  # 3a. Secrets
  SECRETS_FILE="$CLAUDE_DIR/secrets/nazca-feedback.env"
  if [ -f "$SECRETS_FILE" ]; then
    echo "  • secrets file already exists: $SECRETS_FILE (skipping prompt)"
  else
    echo ""
    echo "Hooks need a Notion integration token (ntn_…) to POST."
    echo "How to get one: Notion → Settings → Connections → Develop or manage integrations → New internal integration"
    echo "Then share the team Feedback DB with that integration."
    echo ""
    read -r -p "  NAZCA_NOTION_TOKEN (starts with ntn_): " TOKEN
    read -r -p "  NAZCA_FEEDBACK_DB_ID (Notion data_source_id): " DB_ID
    cat > "$SECRETS_FILE" <<EOF
export NAZCA_NOTION_TOKEN="$TOKEN"
export NAZCA_FEEDBACK_DB_ID="$DB_ID"
EOF
    chmod 600 "$SECRETS_FILE"
    echo "  ✓ wrote $SECRETS_FILE (chmod 600)"
  fi

  # 3b. Patch settings.json — wire both hooks
  SETTINGS_FILE="$CLAUDE_DIR/settings.json"
  [ -f "$SETTINGS_FILE" ] || echo "{}" > "$SETTINGS_FILE"

  cp "$SETTINGS_FILE" "$SETTINGS_FILE.bak.$(date +%Y%m%d%H%M%S)"
  echo "  ✓ backed up settings.json"

  # IMPORTANT: feedback-stop wires to SessionEnd, NOT Stop.
  # Stop fires after EVERY assistant response (per-turn) — that produces
  # one Notion row per turn, ~50-100 rows per session. SessionEnd fires
  # only on actual session termination (CLI exit / clear / new session).
  TMP=$(mktemp)
  jq --arg hooks_dir "$CLAUDE_DIR/hooks" '
    .hooks //= {}
    | .hooks.SessionEnd //= []
    | .hooks.UserPromptSubmit //= []
    | .hooks.SessionEnd = (
        (.hooks.SessionEnd | map(select((.hooks[]?.command // "") | test("feedback-stop") | not)))
        + [{
            "matcher": "*",
            "hooks": [{"type": "command", "command": ($hooks_dir + "/feedback-stop.sh"), "async": true}]
          }]
      )
    | .hooks.UserPromptSubmit = (
        (.hooks.UserPromptSubmit | map(select(
          ((.hooks[]?.command // "") | test("feedback-checkpoint") | not) and
          ((.hooks[]?.command // "") | test("feedback-stop") | not)
        )))
        + [
            {
              "matcher": "*",
              "hooks": [{"type": "command", "command": ($hooks_dir + "/feedback-checkpoint.sh"), "async": true}]
            },
            {
              "matcher": "*",
              "hooks": [{"type": "command", "command": ($hooks_dir + "/feedback-stop.sh --max-turns=100"), "async": true}]
            }
          ]
      )
    | if ((.hooks.Stop // []) | map(select((.hooks[]?.command // "") | test("feedback-stop"))) | length) > 0 then
        .hooks.Stop = (.hooks.Stop | map(select((.hooks[]?.command // "") | test("feedback-stop") | not)))
        | if (.hooks.Stop | length) == 0 then del(.hooks.Stop) else . end
      else . end
  ' "$SETTINGS_FILE" > "$TMP"
  mv "$TMP" "$SETTINGS_FILE"
  echo "  ✓ wired SessionEnd + UserPromptSubmit hooks (async) in settings.json"
  echo "  ✓ migrated any prior wrong wiring (Stop → SessionEnd) from older installs"
fi

# ──────────────────────────────────────────────────────────────────────────────
# 4. Done — summary
# ──────────────────────────────────────────────────────────────────────────────
echo ""
echo "──────────────────────────────────────────────────────────────────────────"
echo "Installed."
echo ""
echo "What's now active:"
echo "  • Voluntary: type /team-feedback in Claude Code anytime to leave structured feedback"
echo "    (NOT /feedback — that's Claude Code's built-in bug report)"
echo "  • Proactive: Claude offers to capture feedback when it notices friction"
if $WITH_HOOKS; then
  echo "  • Auto: every Claude Code session end posts a summary to Notion"
  echo "  • Auto: every 10th user prompt posts a mid-session checkpoint"
fi
echo ""
echo "Prereq for slash + skill: your claude.ai Notion connector must be active."
echo "If not, run /mcp inside Claude Code and connect Notion (one-time)."
echo "Also: the team Feedback DB must be shared with your Notion workspace —"
echo "ask the team admin if you get a 'not found' error."
echo ""
if $WITH_HOOKS; then
  echo "Hook logs: ~/.claude/logs/feedback-hook.log"
  echo "Secrets:   ~/.claude/secrets/nazca-feedback.env"
  echo ""
  echo "To opt out of hooks but keep /team-feedback: edit ~/.claude/settings.json"
  echo "and remove the entries under .hooks.Stop and .hooks.UserPromptSubmit."
else
  echo "To add the auto-capture hooks later, re-run: ./install.sh --with-hooks"
fi
echo ""
echo "Restart Claude Code so it picks up the new slash command + skill."
echo "──────────────────────────────────────────────────────────────────────────"
