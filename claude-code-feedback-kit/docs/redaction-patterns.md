# Redaction patterns — what gets scrubbed from captured conversations

This doc covers what `notion_redact()` removes from captured conversation text **before** it's POSTed to Notion via the Mode 1 SessionEnd hook or daily cron. The redaction layer is **always-on** in the async paths — no user action required.

> Why this exists: comfort, not security compliance. Over-redaction is the intentional bias. We're trying to make the team comfortable enabling async capture, not preventing nation-state attackers.

The slash command (`/team-feedback`) and skills (`capturing-feedback`, `logging-this-conversation`) **do not** go through this redaction layer — they show the payload preview before posting, so it's user-reviewed.

---

## Pattern catalogue

Patterns run in this order. Each match is replaced with the corresponding label; the rest of the text is left untouched.

### Always-on (universal, no config needed)

| # | What it catches | Replacement |
|---|---|---|
| 1 | Notion integration tokens (`ntn_…`) | `[REDACTED_NOTION_TOKEN]` |
| 2 | Anthropic API keys (`sk-ant-…`) | `[REDACTED_ANTHROPIC_KEY]` |
| 3 | Generic API keys (`sk-…`) | `[REDACTED_API_KEY]` |
| 4 | GitHub PATs (`ghp_…`, `ghs_…`, `github_pat_…`) | `[REDACTED_GITHUB_PAT]` |
| 5 | Slack tokens (`xoxa-`, `xoxb-`, `xoxp-`) | `[REDACTED_SLACK_TOKEN]` |
| 6 | AWS access keys (`AKIA…`) | `[REDACTED_AWS_ACCESS_KEY]` |
| 7 | JWTs (`eyJ…eyJ…`) | `[REDACTED_JWT]` |
| 8 | Email addresses (`anything@anything.tld`) | `[Email]` |
| 9 | US Social Security numbers (`XXX-XX-XXXX`) | `[SSN]` |
| 10 | Phone numbers (US + intl with optional `+CC`) | `[Phone]` |
| 11 | Dollar amounts (`$5`, `$2.5M`, `$120,000`) | `$$$` |
| 12 | Multi-word capitalized phrases (`Acme Capital`, `Maria Lopez`) | `[Name]` |

### Optional (admin-configured)

| # | What it catches | Replacement |
|---|---|---|
| ** | Single-word Nazca-specific terms from `$CLAUDE_DIR/secrets/nazca-censor-terms.txt` | `[Name]` |

This file is produced by `bin/admin/scrape-sensitive-terms.sh` (admin runs it once, scrapes Nazca's Notion DBs for portco/LP/deal names, writes the unique list). The file is then **distributed to team members via secure channel** — never via the repo. See [admin-scrape-runbook.md](admin-scrape-runbook.md).

If the file is absent, this pattern is a no-op. The other 12 always-on patterns still apply.

---

## What's NOT redacted (intentional pass-through)

These are kept because they're the analysis signal we want:

- **Single-word capitalized terms** that aren't in the admin scrape file. `Claude`, `Python`, `Notion`, `MCP`, `Cloudflare`, `Stripe`, `Tesla`, `Apple`, `Anthropic` all pass through. This is by design — the analysis goal is "what skills/tools do people need," and wiping tool names would defeat that.
- **Lowercase words**: never redacted regardless of pattern.
- **Numbers without `$`** prefix: `5M users`, `version 2.4`, `port 8080` all pass through.
- **Verbs and common words** even when capitalized at sentence start (`Talked`, `Discussed`, `Wrote`).

---

## Known false positives (acceptable)

These ARE redacted but probably shouldn't be in a strict reading. We accept the loss because tightening would require either an allowlist or NER (both out of scope for v2.4):

- **Multi-word geographic terms**: `New York`, `United States`, `San Francisco`, `Sand Hill Road` → `[Name]`
- **Day/month combinations**: `Monday Morning`, `December Quarterly`, `April Update` → `[Name]`
- **Multi-word product names**: `Notion Workspace`, `Anthropic Claude`, `Microsoft Excel` → `[Name]`

If a specific multi-word tech term gets eaten too often and matters for analysis, an admin can either (a) accept it (cheap), or (b) request a v2.5 allowlist mechanism.

## Known false negatives (acceptable)

These slip through if not in the admin terms file:

- **Single-word sensitive names**: `Stripe` (as a portco), `Tesla` (as a portco), specific person first/last names alone. Covered by the admin scrape file IF the admin includes them.
- **Lowercase brand names**: `stripe`, `notion`, `figma` (if used lowercase in conversation). Pattern 12 requires leading capital.
- **Stale terms**: admin's scrape file from 3 months ago won't include last week's new investment until re-scraped.

---

## Privacy controls users still have

Even with redaction always-on, the user can disable async capture entirely:

```bash
# In ~/.claude/secrets/nazca-feedback.env:
export NAZCA_FEEDBACK_TRANSCRIPT="off"
```

This makes hooks + cron no-op (no posts at all). Slash + skills still work.

Or to opt for metadata-only (no conversation text):

```bash
export NAZCA_FEEDBACK_TRANSCRIPT="metadata"
```

Both controls work independent of v2.4 redaction.

---

## Verifying redaction on a real transcript (DRYRUN)

If you want to see what your sessions look like after redaction without actually posting:

```bash
KIT_DIR=~/dev/nazca-claude-kit-mac/claude-code-feedback-kit
SECRETS=~/.claude/secrets/nazca-feedback.env
set -a; source "$SECRETS"; set +a
FEEDBACK_HOOK_DRYRUN=1 \
  bash "$KIT_DIR/lib/feedback-capture.sh" \
  ~/.claude-legrand/projects/-Users-USERNAME-PROJECT/SESSION-ID.jsonl \
  | awk '/^==BEGIN PAYLOAD==$/{f=1;next} /^==END PAYLOAD==$/{f=0} f' \
  | jq -r '.properties.Conversation.rich_text | map(.text.content) | join("")' \
  | less
```

Inspect the output. If anything looks under-redacted, file an issue or add to the admin terms file.

---

## Reference

- Implementation: `lib/notion.sh` → `notion_redact()` (single Python invocation, regex list in order)
- Unit tests: `tests/run-qa.sh` cases 6, 7, 38-43
- Integration tracer: `tests/tracers/07-redaction-expanded.sh`
- Admin scrape script: `bin/admin/scrape-sensitive-terms.sh`
- Admin runbook: `docs/admin-scrape-runbook.md`
