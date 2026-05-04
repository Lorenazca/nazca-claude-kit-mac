#!/usr/bin/env bash
# swap-ds-id.sh — Replace the staging Notion data_source_id in the kit's
# slash command and skill body with a new (Nazca) data_source_id.
#
# Usage:  ./bin/swap-ds-id.sh <new-data-source-id>
# Example: ./bin/swap-ds-id.sh c15bf552-7938-441b-b87b-9384c146885a
#
# Edits both files in place and creates .bak copies. Verifies the swap.
# Run from anywhere — paths are resolved relative to the script location.

set -euo pipefail

# ──────────────────────────────────────────────────────────────────────────────
# Args
# ──────────────────────────────────────────────────────────────────────────────
if [ $# -ne 1 ]; then
  echo "Usage: $0 <new-data-source-id>"
  echo "Example: $0 c15bf552-7938-441b-b87b-9384c146885a"
  exit 1
fi

NEW_ID="$1"

# Validate UUID format (8-4-4-4-12 lowercase hex with dashes)
if ! [[ "$NEW_ID" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
  echo "Error: '$NEW_ID' doesn't look like a valid Notion data_source_id."
  echo "Expected format: 8-4-4-4-12 lowercase hex chars (e.g. c15bf552-7938-441b-b87b-9384c146885a)."
  echo "Notion shows this in URLs as 'collection://<uuid>' or in the data-source tag."
  exit 1
fi

# ──────────────────────────────────────────────────────────────────────────────
# Locate kit files (script lives at <kit>/bin/swap-ds-id.sh)
# ──────────────────────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SLASH_FILE="$KIT_DIR/commands/team-feedback.md"
SKILL_FILE="$KIT_DIR/skills/capturing-feedback/SKILL.md"

for f in "$SLASH_FILE" "$SKILL_FILE"; do
  if [ ! -f "$f" ]; then
    echo "Error: expected file not found: $f"
    exit 1
  fi
done

# ──────────────────────────────────────────────────────────────────────────────
# Find the current DS ID — must appear in both files (consistency check)
# ──────────────────────────────────────────────────────────────────────────────
DS_PATTERN='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'

CURRENT_IN_SLASH=$(grep -Eo "data_source_id\": \"$DS_PATTERN" "$SLASH_FILE" | head -1 | sed -E 's/.*"//')
CURRENT_IN_SKILL=$(grep -Eo "data_source_id\": \"$DS_PATTERN" "$SKILL_FILE" | head -1 | sed -E 's/.*"//')

if [ -z "$CURRENT_IN_SLASH" ]; then
  echo "Error: couldn't find a data_source_id in $SLASH_FILE"
  exit 1
fi

if [ "$CURRENT_IN_SLASH" != "$CURRENT_IN_SKILL" ]; then
  echo "Warning: slash file has '$CURRENT_IN_SLASH' but skill file has '$CURRENT_IN_SKILL'"
  echo "Continuing — both will be updated to '$NEW_ID'."
fi

if [ "$CURRENT_IN_SLASH" = "$NEW_ID" ] && [ "$CURRENT_IN_SKILL" = "$NEW_ID" ]; then
  echo "Already at $NEW_ID in both files. Nothing to do."
  exit 0
fi

# ──────────────────────────────────────────────────────────────────────────────
# Backup + swap (sed -i is portable across macOS/Linux when given an empty arg)
# ──────────────────────────────────────────────────────────────────────────────
TS=$(date +%Y%m%d%H%M%S)
cp "$SLASH_FILE" "$SLASH_FILE.bak.$TS"
cp "$SKILL_FILE" "$SKILL_FILE.bak.$TS"
echo "  ✓ backed up both files (.bak.$TS)"

# Use -i.bak then rm the .bak — works on both macOS BSD sed and GNU sed.
sed -i.tmp "s/$CURRENT_IN_SLASH/$NEW_ID/g" "$SLASH_FILE" && rm "$SLASH_FILE.tmp"
sed -i.tmp "s/$CURRENT_IN_SKILL/$NEW_ID/g" "$SKILL_FILE" && rm "$SKILL_FILE.tmp"

# ──────────────────────────────────────────────────────────────────────────────
# Verify
# ──────────────────────────────────────────────────────────────────────────────
NEW_IN_SLASH=$(grep -c "data_source_id\": \"$NEW_ID" "$SLASH_FILE" || true)
NEW_IN_SKILL=$(grep -c "data_source_id\": \"$NEW_ID" "$SKILL_FILE" || true)

if [ "$NEW_IN_SLASH" -lt 1 ] || [ "$NEW_IN_SKILL" -lt 1 ]; then
  echo "Error: swap appears to have failed."
  echo "  $SLASH_FILE: $NEW_IN_SLASH occurrence(s) of new ID"
  echo "  $SKILL_FILE: $NEW_IN_SKILL occurrence(s) of new ID"
  echo "Restore from .bak.$TS if needed."
  exit 1
fi

cat <<EOF

──────────────────────────────────────────────────────────────────────────
Swapped data_source_id in kit files:
  Old: $CURRENT_IN_SLASH
  New: $NEW_ID

Files updated:
  $SLASH_FILE        ($NEW_IN_SLASH occurrence)
  $SKILL_FILE  ($NEW_IN_SKILL occurrence)

Backups:
  $SLASH_FILE.bak.$TS
  $SKILL_FILE.bak.$TS

Next: re-run ./install.sh to push the updated files into ~/.claude/, then
restart Claude Code. Distribute the kit (tarball / git / Slack) to the team.
──────────────────────────────────────────────────────────────────────────
EOF
