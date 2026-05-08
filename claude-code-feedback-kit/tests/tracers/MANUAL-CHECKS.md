# Manual integration checks (not auto-runnable from bash)

These integration surfaces require a live Claude Code session or human-in-the-loop. Run them manually after install if you want full confidence.

## M1 — claude.ai Notion connector reaches the v2.2 DB

The MCP tools available inside Claude Code can't be invoked from a bash shell. To verify your `claude.ai` Notion connector reaches the Feedback DB:

In a fresh Claude Code session, run:

```
/mcp
```

Confirm the `claude.ai Notion` connector shows ✓ Connected. Then ask Claude:

> Use `mcp__claude_ai_Notion__notion-fetch` to retrieve data source `e3213e6f-954a-4211-9837-8e1fffe01786` and tell me how many properties it has.

**Pass:** Claude reports 18 properties.
**Fail:** 404 → DB not shared with the connector. Either share via Notion UI (Settings → Connections → add `claude.ai`), or rely solely on the `notion-nazca` token-backed MCP server.

## M2 — `/team-feedback` posts a row end-to-end

In a fresh Claude Code session:

```
/team-feedback I'm testing the v2.2 install
```

Walk through the 3 questions. Confirm the row appears in Notion with `Source: voluntary-feedback`, `Summary status: pending`, your typed feedback in `User feedback`.

**Pass:** Row appears. **Fail:** Read the error message — usually means MCP path mismatch (see M1) or schema field name typo.

## M3 — `capturing-feedback` skill triggers on friction

In a fresh Claude Code session, type something showing friction:

```
ugh, this isn't working
```

The `capturing-feedback` skill should activate automatically and offer to capture feedback.

**Pass:** Skill offers. **Fail:** Skill not loaded — check `~/.claude/skills/capturing-feedback/SKILL.md` exists and Claude Code restarted since install.

## M4 — `logging-this-conversation` skill triggers on explicit log intent

In a fresh Claude Code session, after some real conversation, type:

```
log this conversation to the Nazca DB
```

The `logging-this-conversation` skill should activate and capture a structured summary.

**Pass:** Row appears with `Source: log-on-demand`. **Fail:** Same diagnostic as M3.

## M5 — SessionEnd hook fires when Claude Code exits

In a fresh Claude Code session, run a few prompts (5+). Then exit via Ctrl+C or `/quit`.

Wait 5 seconds. Check:

```bash
tail -5 ~/.claude-legrand/logs/feedback-hook.log
```

**Pass:** Recent line `[capture] posted (sid=..., source=auto-session-end, ...)`. **Fail:** No recent post → hook not wired in `settings.json`, or `feedback-capture.sh` errored (look earlier in the log).

## M6 — `/summarize-pending` (admin)

This skill is admin-only and not installed by `install.sh`. To run it:

From the kit's git checkout:

```bash
# In a Claude Code session, with the slash command body available:
/summarize-pending --dry-run --max-rows=3
```

Or copy the file manually to `~/.claude-legrand/commands/` for the duration of the admin run, then remove.

---

**Why these are manual:** they all need an interactive Claude Code session with MCP servers loaded. Bash subshells run by `install.sh` don't have access to MCP tools.

If any of M1–M5 fail, the kit isn't fully functional even if all auto-tracers passed. The auto-tracers (`00-run-all.sh`) cover ~80% of the integration surface; M1–M5 cover the remaining ~20% that's interactive-only.
