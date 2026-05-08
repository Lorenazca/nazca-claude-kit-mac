# Claude Code Feedback DB — Schema (v2.2)

**Database name:** `Claude Code Feedback`
**Workspace:** Nazca (`nazcavc`)
**Live data_source_id:** `e3213e6f-954a-4211-9837-8e1fffe01786`

The canonical schema lives in `notion/schema.json` (machine-readable). This file is the human-readable reference. They must agree.

`bin/setup-notion-db.sh` reads `schema.json` and PATCHes the live data source. Re-run it any time `schema.json` changes.

## Properties (18 total)

| Property | Type | Allowlist / notes |
|---|---|---|
| **Entry** | title | Row title. Set per source: `Feedback: <user> @ <hh:mm>` (slash), `Feedback (proactive): …` (skill), `Logged: <user> …` (logging skill), `Session: <date> <hh:mm>` (session-end hook), `Daily capture: …` (cron) |
| **Source** | select | `voluntary-feedback`, `proactive-skill-prompt`, `auto-session-end`, `auto-daily-cron`, `log-on-demand` (active). Legacy values `auto-checkpoint` and `auto-long-session` retained for any pre-v2.2 rows. |
| **Summary status** | select | `pending`, `in-progress`, `done`, `failed`. Admin's idempotency marker for `/summarize-pending`. |
| **User** | rich_text | `NAZCA_FEEDBACK_USER` from secrets file (e.g., "Loren"); falls back to OS `$USER`. |
| **Session ID** | rich_text | Claude Code session UUID. Lets analysis group rows by session. |
| **Turn count** | number | Number of user prompts in the captured window. |
| **Session minutes** | number | Wall-clock duration of session up to capture time. |
| **Created at** | date | ISO 8601 with time. |
| **Working directory** | rich_text | `$PWD` at capture, or first `cwd` from transcript. |
| **User feedback** | rich_text | What the user typed (slash) or what the skill captured (skill). Empty for hook + cron rows. |
| **Sentiment** | select | `positive`, `friction`, `blocker`, `neutral`. Set at slash/skill time; empty for hooks. |
| **Friction type** | multi_select | `slow`, `confusing`, `wrong-output`, `tool-failure`, `permission-block`, `model-misread-task`, `spanish-language-quality`, `notion-mcp-issue`, `other`. Filled by `/summarize-pending` admin script. |
| **Summary** | rich_text | Model-generated 3-5 sentence summary. Filled by admin script. |
| **Workflow opportunities** | rich_text | Model-suggested skill/system improvements. Filled by admin script. |
| **Conversation chars** | number | Char length of `Conversation` field (0 in metadata mode, 0 for slash/skill rows). |
| **Conversation** | rich_text | Multi-element rich_text holding the conversation-only transcript (drops tool ceremony). Up to 100 elements × ~1900 chars = ~190KB. Tail-truncated for long sessions. |
| **Language detected** | select | `en`, `es`, `mixed`, `unknown`. Heuristic from transcript content. |
| **Reviewed** | checkbox | Manual triage flag. |

## Why these fields

- **Source** is the primary discriminator. Filter views by it: "show only voluntary", "show all auto-captures", etc.
- **Summary status** drives the admin processing queue. `pending` rows are what `/summarize-pending` picks up.
- **Conversation** is the highest-value field for analysis — agents fetch the whole row in one API call and can read the full transcript directly from the property (no page-body chunked-block walking needed).
- **User feedback** is what the user explicitly typed. Distinct from `Conversation` (which is the auto-captured transcript). Both can co-exist on slash/skill rows.
- **Friction type** + **Workflow opportunities** are the analysis output — drive product decisions about which skills to build.

## Schema evolution

| Version | Source | Notable changes |
|---|---|---|
| v1 | `auto-stop-hook`, `periodic-checkpoint`, `voluntary-feedback`, `proactive-skill-prompt` (4) | Original. 16 fields. Used `What I tried`, `What worked or didn't`, `Friction or suggestion`, `Recent user messages`, `Tools or commands` (all retired). |
| v2 | + `auto-checkpoint`, `auto-long-session`, `auto-session-end` (renamed from `auto-stop-hook`) | Added `Summary status`, `User feedback`, `Friction type`, `Summary`, `Workflow opportunities`, `Recent transcript`, `Transcript chars`. Page body held chunked transcript code blocks. |
| **v2.2** (current) | + `auto-daily-cron`, `log-on-demand` | Replaced `Recent transcript` + `Transcript chars` with `Conversation` + `Conversation chars` (multi-element rich_text in single property — agent-fetchable in one call). Retired UserPromptSubmit-driven checkpoint + long-session triggers. |

## Re-running schema setup

If you change `schema.json` (add a property, change an allowlist):

```bash
bash bin/setup-notion-db.sh
```

This is idempotent — it only PATCHes properties that don't exist or differ. To DELETE a property, PATCH it to `null` separately:

```bash
source ~/.claude-legrand/secrets/nazca-feedback.env
curl -X PATCH "https://api.notion.com/v1/data_sources/e3213e6f-954a-4211-9837-8e1fffe01786" \
  -H "Authorization: Bearer $NAZCA_NOTION_TOKEN" \
  -H "Notion-Version: 2025-09-03" \
  -H "Content-Type: application/json" \
  -d '{"properties":{"FieldToRemove":null}}'
```
