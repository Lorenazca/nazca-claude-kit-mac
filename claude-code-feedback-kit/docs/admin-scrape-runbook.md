# Admin runbook — Notion sensitive-terms scrape

For the one admin per team who owns the Notion integration token. This walks through producing and distributing the `nazca-censor-terms.txt` file that the feedback kit's redaction layer uses to catch single-word Nazca-specific names (portcos, LPs, deal codenames).

If you're a regular team member, skip this. You only need the file an admin distributes to you (Step 4 below).

---

## What this does

`bin/admin/scrape-sensitive-terms.sh` queries one or more Notion DBs you specify, extracts the title-property text from each row, deduplicates, and writes the result to a local file. That file is then read at capture time by `lib/notion.sh` → `notion_redact()` and any match is replaced with `[Name]` in the redacted conversation.

The scrape is **one-time** — there's no recurring fetch. You re-run it when your portfolio changes (new investment, new LP signed) or quarterly as a baseline refresh.

The output file lives in `~/.claude/secrets/` (gitignored), is `chmod 600`, and **never goes into the repo**. It contains your portfolio in plaintext — treat it like a credential.

---

## One-time setup (admin only)

### Step 1: Identify which Notion DBs to scrape

You probably already have these in your Nazca workspace. Common candidates:

- **Portfolio Companies** — current investments (catches "Acme Capital", "Stripe", etc.)
- **Limited Partners** — LP individuals + entities (catches person names)
- **Active Deals** — in-progress diligence (catches deal codenames like "Project Phoenix")
- **Fund I/II/III/IV LPs** — historical LP lists if separate from current
- **Advisors / Operators** — named individuals if you track them

For each DB, get its `data_source_id` — the UUID after `collection://` in the Notion share URL, OR queryable via `notion-fetch` on the database page.

### Step 2: Confirm the integration token has access to each DB

In Notion, open each DB → ⋯ menu → **Connections** → confirm the **Nazca Feedback Kit** integration (or whatever you named it) is connected. If not, click to share. Without this, the API returns 404.

### Step 3: Edit the script

Open `claude-code-feedback-kit/bin/admin/scrape-sensitive-terms.sh`. Find the `SCRAPE_DBS` array near the top:

```bash
SCRAPE_DBS=(
  # "11111111-1111-1111-1111-111111111111|PORTCO|Portfolio Companies"
  # "22222222-2222-2222-2222-222222222222|LP|Limited Partners"
  # "33333333-3333-3333-3333-333333333333|DEAL|Active Deals"
)
```

Uncomment and fill in real values. Format per entry: `DATA_SOURCE_ID|CATEGORY|HUMAN_NAME`.

- `DATA_SOURCE_ID` — UUID, lowercase hex with dashes
- `CATEGORY` — short tag (`PORTCO`, `LP`, `DEAL`, etc.). Currently all map to `[Name]` in the redactor; the tag is preserved in the output file for future v2.5 work that may emit category-specific labels.
- `HUMAN_NAME` — only used in stdout logs while the script runs.

Commit this edit to a **private branch or fork** — don't push to the public `Lorenazca/nazca-claude-kit-mac` with real DB IDs in the script. Either keep your local edits uncommitted, or maintain a private internal fork for admin tools. (The DB IDs alone aren't secrets — but exposing them tells the world which DBs Nazca uses for what.)

### Step 4: Run the scrape

```bash
cd ~/dev/nazca-claude-kit-mac
bash claude-code-feedback-kit/bin/admin/scrape-sensitive-terms.sh --dry-run
```

`--dry-run` prints to stdout without writing. Inspect for sanity:
- Names look right (no garbage, no empty entries)
- Counts match expectations per DB
- No unexpected entries (e.g. column-property values leaking through)

If something looks off (e.g. one DB returned 0 terms), check Notion sharing for that DB. The script logs per-DB counts for diagnostics.

Once dry-run looks good, run for real:

```bash
bash claude-code-feedback-kit/bin/admin/scrape-sensitive-terms.sh
```

Default output path: `~/.claude/secrets/nazca-censor-terms.txt` (chmod 600).

To customize:
```bash
bash claude-code-feedback-kit/bin/admin/scrape-sensitive-terms.sh -o /tmp/terms-2026-05-12.txt
```

### Step 5: Distribute to team

The file is plaintext + secret. Send via:
- **Signal** — preferred
- **Encrypted email** (PGP, ProtonMail, etc.)
- **Direct AirDrop / USB** for in-person
- **NOT** Slack, NOT email, NOT GitHub, NOT Notion as an attachment

Each team member places the file at `$CLAUDE_CONFIG_DIR/secrets/nazca-censor-terms.txt` and runs `chmod 600` on it. If they have `CLAUDE_CONFIG_DIR` set to something other than `~/.claude` (per their machine config), use their path.

Confirm with each team member that they ran:
```bash
chmod 600 ~/.claude/secrets/nazca-censor-terms.txt
ls -la ~/.claude/secrets/nazca-censor-terms.txt
```
The output should show `-rw-------` (owner-only read/write).

---

## When to re-scrape

Recommended cadence:

- **After each new portfolio addition** — close a deal, add an LP → re-scrape and redistribute
- **At least quarterly** — catches any drift you've forgotten about
- **If a team member reports a sensitive term not getting redacted** — re-scrape, check if your DBs include that term, add if missing

Re-running the script overwrites the output file. Re-distribution is manual via the same secure channel.

---

## Verifying it works on a user's machine

After a team member receives + installs the file, they can sanity-test:

```bash
SECRETS=~/.claude/secrets/nazca-feedback.env
set -a; source "$SECRETS"; set +a
KIT=~/dev/nazca-claude-kit-mac/claude-code-feedback-kit
echo "Talked to FirstPortcoName today about $5M term sheet" \
  | python3 -c "
import sys, subprocess, os
os.environ['CLAUDE_CONFIG_DIR'] = os.path.expanduser('~/.claude')
print(subprocess.check_output(['bash','-c',f'source {os.environ.get(\"KIT\")}/lib/notion.sh; notion_redact \"$(cat)\"'], stdin=sys.stdin, text=True))
"
```

Or simpler — they trigger a Claude Code session, type `/quit`, then check `~/.claude/logs/feedback-hook.log` for a successful capture, then inspect the row in Notion's Feedback DB. The `Conversation` field should show `[Name]` where the portco name was.

---

## Troubleshooting

**`HTTP 404 querying <ds_id>`**: the integration token isn't shared with that DB. Open the DB in Notion → ⋯ → Connections → add the integration.

**`HTTP 401`**: token is invalid or revoked. Rotate per `docs/token-management.md` and re-distribute.

**`HTTP 429`**: rate limit. Wait a minute and re-run. Notion API is fairly lenient but mass-scraping 1000+ rows in one shot can trip it.

**Output file has weird entries** (e.g. empty strings, just whitespace, "Untitled"): the script extracts whatever's in the title property. Untitled rows produce empty strings (filtered) or literally "Untitled" (passes through). Clean up the DBs in Notion or filter post-scrape with a manual edit.

**Re-scrape replaces my hand-edited terms**: the script overwrites the file. If you've manually appended custom terms, re-add them after each scrape. (Future v2.5 may support a separate "manual additions" file that gets merged.)

---

## Reference

- Script: `bin/admin/scrape-sensitive-terms.sh`
- Output: `$CLAUDE_CONFIG_DIR/secrets/nazca-censor-terms.txt` (default)
- Redaction integration: `lib/notion.sh` → `notion_redact()`
- Pattern documentation: `docs/redaction-patterns.md`
- Token management: `docs/token-management.md`
