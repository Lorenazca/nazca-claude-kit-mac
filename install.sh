#!/usr/bin/env bash
# install.sh — Master installer for the Nazca Claude Code kit.
#
# Installs in this order:
#   0. Pre-flight checks (warns about missing system prereqs, doesn't auto-install)
#   1. Claude Code Feedback Kit — runs the inner kit's installer with NO flag,
#      so the user picks Mode 1 (with hooks + token) or Mode 2 (slash + skills
#      only, no token) interactively. Master takes --with-hooks/--no-hooks
#      flags to skip that prompt for scripted/automated installs.
#   2. Nazca workspace skills (analyzing-financial-statements, investment-analysis,
#      ai-data-analyst, statistical-analysis) → ~/Nazca/.claude/skills/
#   3. EDGAR MCP — Code path writes ~/Nazca/.mcp.json; Cowork path prints UI steps.
#   4. SOLID + Tracer Bullet reference docs → ~/Nazca/Solid and Tracer Bullet Skills/
#
# Run from the kit dir. Idempotent.

set -euo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAZCA_DIR="${NAZCA_DIR:-$HOME/Nazca}"

# Pass-through flag for the inner Feedback Kit installer. If the user passed
# --with-hooks or --no-hooks at the master level, forward it; otherwise the
# inner installer prompts the user interactively (Mode 1 = with hooks/token,
# Mode 2 = slash + skills only).
FEEDBACK_KIT_FLAG=""
for arg in "$@"; do
  case "$arg" in
    --with-hooks) FEEDBACK_KIT_FLAG="--with-hooks" ;;
    --no-hooks)   FEEDBACK_KIT_FLAG="--no-hooks" ;;
    -h|--help)
      cat <<EOF
Usage: $0 [--with-hooks | --no-hooks]
  (no flag)     Inner Feedback Kit installer prompts user to pick Mode 1 or 2
  --with-hooks  Force Feedback Kit Mode 1 (hooks + daily cron + token)
  --no-hooks    Force Feedback Kit Mode 2 (slash + skills only, no token)
EOF
      exit 0 ;;
  esac
done

echo "════════════════════════════════════════════════════════════════════════"
echo "Nazca Claude Code Kit — Installer"
echo "════════════════════════════════════════════════════════════════════════"
echo ""

# ──────────────────────────────────────────────────────────────────────────────
# 0. Pre-flight: check system prereqs, suggest installs, never auto-install
# ──────────────────────────────────────────────────────────────────────────────
echo "──── Step 0/4: Pre-flight ────"

PLATFORM="$(uname -s)"
MISSING=()

# Required for the kit itself — honor CLAUDE_CONFIG_DIR (some users with
# multiple workspace profiles point Claude Code at a non-default config dir).
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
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

# Optional but recommended (for EDGAR MCP via Claude Code path)
if ! command -v uvx >/dev/null 2>&1; then
  MISSING+=("uv (uvx)      — curl -LsSf https://astral.sh/uv/install.sh | sh")
else
  echo "  ✓ uvx           $(uvx --version 2>&1 | head -1)"
fi

# Helpful but not strictly required (the workshop uses these)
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
    MISSING+=("python3       — brew install python@3.11  (used by some skills)")
  else
    MISSING+=("python3       — install via your distro's package manager")
  fi
else
  echo "  ✓ python3       $(python3 --version 2>&1)"
fi

# Homebrew on macOS — only relevant if other things are missing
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
  # Hard-fail only on jq (the hooks need it). Soft-warn the rest.
  if ! command -v jq >/dev/null 2>&1; then
    echo "  jq is required for the Stop + checkpoint hooks. Install it and re-run."
    exit 1
  fi
  read -r -p "  Continue anyway with missing optional tools? [y/N] " yn
  yn=${yn:-N}
  if [[ ! "$yn" =~ ^[Yy]$ ]]; then
    echo "  Aborted. Install the missing tools and re-run ./install.sh"
    exit 1
  fi
fi
echo ""

# ──────────────────────────────────────────────────────────────────────────────
# 1. Feedback Kit — pass-through flag (or prompt) for hooks-mode choice
# ──────────────────────────────────────────────────────────────────────────────
echo "──── Step 1/4: Feedback Kit ────"
if [ -n "$FEEDBACK_KIT_FLAG" ]; then
  "$KIT_DIR/claude-code-feedback-kit/install.sh" "$FEEDBACK_KIT_FLAG"
else
  # No flag → inner installer prompts the user to pick Mode 1 (with hooks +
  # token) or Mode 2 (slash + skills only). User chooses; we never force.
  "$KIT_DIR/claude-code-feedback-kit/install.sh"
fi
echo ""

# ──────────────────────────────────────────────────────────────────────────────
# 2. Nazca workspace + skills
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
  cp -R "$KIT_DIR/nazca-skills/"* "$NAZCA_DIR/.claude/skills/"
  echo "  ✓ installed skills in $NAZCA_DIR/.claude/skills/:"
  find "$NAZCA_DIR/.claude/skills/" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; | sed 's/^/    - /'
fi
echo ""

# ──────────────────────────────────────────────────────────────────────────────
# 3. EDGAR MCP — branch on Claude Code vs Claude Cowork
# ──────────────────────────────────────────────────────────────────────────────
echo "──── Step 3/4: EDGAR MCP (SEC data) ────"
echo "  Setting up BOTH paths so you're covered whichever Claude product you use."
echo ""
if [ -z "$SKIP_NAZCA" ]; then
  # ─── Claude Code path: write ~/Nazca/.mcp.json ───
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

  # ─── Claude Cowork path: print UI instructions ───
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
# Done
# ──────────────────────────────────────────────────────────────────────────────
cat <<EOF
════════════════════════════════════════════════════════════════════════
✓ Install complete.

Now active across all Claude Code sessions on this machine:
  • /team-feedback         — voluntary feedback (anytime, English or Spanish)
  • capturing-feedback     — Claude offers when it sees friction
  • Stop hook              — auto-records session at end
  • Checkpoint hook        — auto-records every 10 prompts

Active when you start Claude in $NAZCA_DIR (cd $NAZCA_DIR && claude):
  • analyzing-financial-statements — financial ratios + metrics
  • investment-analysis            — equities, gold, bitcoin, etc.
  • ai-data-analyst                — Python data analysis + viz
  • statistical-analysis           — descriptive stats, hypothesis testing
  • EDGAR MCP                      — SEC filing data (Code path: via uvx)

Reference docs:
  $NAZCA_DIR/Solid and Tracer Bullet Skills/

Next steps:
  1. Restart Claude Code so it picks up the new commands + skills.
  2. Verify with the prompts in README.md → "Verify it works".
════════════════════════════════════════════════════════════════════════
EOF
