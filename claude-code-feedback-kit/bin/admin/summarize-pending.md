# /summarize-pending

Admin batch summarizer. Reads pending rows from the team Feedback DB, generates summaries via the active Claude Code session (no Anthropic API key — uses the user's claude.ai subscription), PATCHes them with `Summary`, `Friction type`, `Workflow opportunities`, and `Summary status: done`.

**This is an admin tool.** Run it weekly (or as needed) to clear the pending queue. Default: process up to 20 rows per run with auto-apply. `--dry-run` previews without writing.

## When to run this

- After a sprint of team usage when pending rows have accumulated.
- After re-installing the kit on a new machine and you want backfill.
- Routinely (e.g., Friday afternoon) so the DB stays clean.

## Args

- `--dry-run` — generate summaries, print what would be PATCHed, do NOT write.
- `--max-rows=N` — cap rows processed per run (default 20). Re-run to drain a large queue.
- `--source=<value>` — filter to one Source value (e.g., `--source=voluntary-feedback`).
- `--reset-stuck` — pre-step: flip rows stuck at `in-progress` for >30 min back to `pending` (for crash recovery; rare).

Combine: `/summarize-pending --dry-run --max-rows=5 --source=auto-checkpoint` previews 5 checkpoint rows without writing.

## Adherence guards (READ THIS, MODEL)

**This script is the entire workflow. Do not improvise. Do not invent fields. Do not skip steps.**

- **STOP** after Step 5 of each row's loop. Do not process more rows than `max_rows`.
- **Use ONLY** these property names: `Entry`, `Source`, `Summary status`, `User`, `Session ID`, `Turn count`, `Session minutes`, `Created at`, `Working directory`, `User feedback`, `Sentiment`, `Friction type`, `Summary`, `Workflow opportunities`, `Transcript chars`, `Recent transcript`, `Language detected`, `Reviewed`.
- **`Summary status` allowlist:** `pending`, `in-progress`, `done`, `failed`. Nothing else.
- **`Friction type` allowlist (multi_select, can pick multiple):** `slow`, `confusing`, `wrong-output`, `tool-failure`, `permission-block`, `model-misread-task`, `spanish-language-quality`, `notion-mcp-issue`, `other`. **Do not invent values like "confused" or "context-loss" — use the listed values.** Pick 0 to 3 that fit the row.
- **Language preservation:** detect source language from `Language detected` field (or infer from `User feedback` + transcript). Generate `Summary` and `Workflow opportunities` IN THAT LANGUAGE. **No silent translation to English.**
- **Concurrency:** another admin may be running this command at the same time. The `in-progress` status is a mutex — once you set it on a row, don't worry about race conditions on that row. If you see a row already at `in-progress` (shouldn't happen given the query filter, but just in case), skip it.

## Step 1 — Parse args

Inspect `$ARGUMENTS`. Extract:
- `dry_run` — true if `--dry-run` present
- `max_rows` — int, default 20
- `source_filter` — string or null
- `reset_stuck` — true if `--reset-stuck` present

If `reset_stuck` is true: query for rows with `Summary status == in-progress` AND `Created at` more than 30 minutes ago, PATCH each back to `pending`. Print how many were reset. Then continue with the normal flow (so admin can `--reset-stuck` and process in one command).

## Step 2 — Query pending rows

Call `mcp__notion-nazca__API-query-data-source` or `notion-fetch` to query the data source `e3213e6f-954a-4211-9837-8e1fffe01786` for rows where:
- `Summary status` equals `pending`
- (optional) `Source` equals `<source_filter>` if provided

Sort by `Created at` ascending. Limit to `max_rows`. If MCP returns no rows: print "Queue is empty. Nothing to summarize." and stop.

If query returned ≥ `max_rows` rows: note this so you can print "More rows pending — re-run /summarize-pending to continue" at the end.

## Step 3 — Per-row loop

For each row in the query result, do steps 3a-3e in order. **Process them one at a time, sequentially.** Do not parallelize.

### 3a. Mark in-progress (if not dry-run)

Call `mcp__notion-nazca__API-patch-page` with:
```
page_id: <row id>
properties: {"Summary status": "in-progress"}
```

This is the mutex. Do it BEFORE generating the summary so other concurrent runners skip this row.

If `dry_run`: skip this PATCH.

### 3b. Read full page body

Call `mcp__notion-nazca__API-retrieve-a-page` with `id: <row id>` to retrieve the page body. Reassemble the transcript by concatenating the text content of all code blocks in order.

### 3c. Branch on content

Look at `Transcript chars` and `User feedback`:

- **`Transcript chars > 0`** (full mode row, hook OR slash/skill with transcript): generate `Summary` (3-5 sentences), `Friction type` (0-3 from allowlist), `Workflow opportunities` (1-3 sentences) based on FULL transcript + `User feedback` (if present). Cite specifics from the transcript. Generate IN THE SOURCE LANGUAGE (`Language detected` field, or infer).

- **`Transcript chars == 0` AND `User feedback` non-empty** (metadata-mode slash/skill row): generate based on `User feedback` + metadata only. Summary should reference the user's typed feedback explicitly. Generate IN SOURCE LANGUAGE.

- **`Transcript chars == 0` AND `User feedback` empty** (metadata-mode hook row): set:
  - `Summary` = `"metadata-only capture (user opted out of transcript collection); no analytical content available"`
  - `Friction type` = empty (no values)
  - `Workflow opportunities` = empty
  - `Status` = `done`
  - **Skip generation** — do NOT spend a model turn. Move to step 3d directly.

### 3d. PATCH the row (if not dry-run)

Call `mcp__notion-nazca__API-patch-page` with:
```
page_id: <row id>
properties: {
  "Summary": "<your generated summary>",
  "Friction type": [list of 0-3 allowlisted values],
  "Workflow opportunities": "<your generated suggestions>",
  "Summary status": "done"
}
```

If the PATCH errors: PATCH `Summary status: failed` instead, log the error, and continue with the next row. **Do not abort the whole batch on one failure.**

If `dry_run`: print the proposed payload to chat instead. Do NOT call PATCH.

### 3e. Log

Append one line to `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/logs/feedback-summarizer.log`:
```
<ISO timestamp> <row_id> <done|failed|dryrun> <first 80 chars of summary>
```

Use Bash:
```bash
LOG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/logs"
mkdir -p "$LOG_DIR"
echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") <row_id> <status> <summary_preview>" >> "$LOG_DIR/feedback-summarizer.log"
```

## Step 4 — Final report

After the loop, print to chat:
```
Summarized: <N> rows
  - done: <count>
  - failed: <count>
  - skipped (metadata-only): <count>

Log: $CLAUDE_CONFIG_DIR/logs/feedback-summarizer.log
```

If query returned ≥ `max_rows`:
```
More pending rows in queue. Re-run /summarize-pending to continue.
```

## Step 5 — STOP

Do not loop back to Step 2. Do not process more rows than `max_rows`. Do not invent additional cleanup actions. Stop.

## If MCP unavailable

If `mcp__notion-nazca__*` tools aren't available:
> "The `notion-nazca` MCP server isn't registered. Run the install script (it adds the server) then restart Claude Code."

If the data source 404s:
> "Can't find the Nazca Feedback DB. The integration token doesn't have access to `e3213e6f-954a-4211-9837-8e1fffe01786` — re-share via Notion → Settings → Connections."

$ARGUMENTS
