# Claude Code Feedback Kit (v2.2) — module reference

Module-level reference for the feedback kit. **No installer of its own** — install via the repo-root `../install.sh` (a single master installer covers everything in this repo).

This README documents the kit's internals — capture mechanisms, file layout, architecture, admin tooling, and lessons learned. Useful when debugging the kit or extending it; not needed for end-user install.

> Para instalar, corre el instalador maestro en la raíz del repo (`../install.sh`). Este archivo documenta los internals del kit.

---

## What it does / Qué hace

Four ways to capture feedback, all writing to the same Notion database:

| Mechanism | When | Effort |
|---|---|---|
| **`/team-feedback`** (slash command) | You type it | One command, 3 short questions, ~30 seconds |
| **`capturing-feedback`** (auto skill) | Claude detects friction or strong praise | "Yes" + 2 short questions |
| **`logging-this-conversation`** (auto skill) | You say "log this" / "record this" / "save this conversation" | Zero — captures a structured summary directly |
| **Async capture** *(opt-in)* | Session end (Ctrl+C / `/quit`) AND daily 4am cron for sessions still open | Zero — runs in background |

The three model-driven mechanisms (slash + 2 skills) run via Notion MCP. The async capture runs as shell scripts via Claude Code hooks + macOS launchd.

---

## What gets captured

**Captured (in `full` mode):** session metadata (user, working dir, duration, turn count, language) + conversation-only transcript (user prompts + assistant text — no tool ceremony, no file contents, no commands). Stored as multi-element rich_text in the Notion `Conversation` property.

**Privacy controls (opt-out levels):**
- `full` (default) — full conversation transcript + metadata
- `metadata` — metadata only, no transcript content
- `off` — async hooks/cron don't fire at all (slash + skills still work)

Set via `NAZCA_FEEDBACK_TRANSCRIPT` in `~/.claude/secrets/nazca-feedback.env`. Per-user, no admin override.

**Baseline secret redaction (always on):** integration tokens (`ntn_…`), API keys (`sk-ant-…`, `sk-…`), GitHub PATs (`ghp_…`, `ghs_…`, `github_pat_…`), Slack tokens (`xox[abp]-…`), AWS access keys, JWTs.

**NOT captured:** tool calls + tool results (drops "ceremony" — focuses on intent), file contents read by tools, anything outside Claude Code.

---

## Install

Run the repo-root installer:

```bash
cd ~/path/to/nazca-claude-kit-mac
./install.sh
```

The master installer prompts you to pick one of two modes for this kit:

- **Mode 1 — WITH async capture (hooks + daily cron):** slash + skills PLUS a SessionEnd hook + daily 4am cron. Captures conversations automatically when sessions end (or daily for sessions that don't end via Ctrl+C). **Requires** a Notion integration token from your team admin. Power-user flag: `./install.sh --with-hooks`.
- **Mode 2 — slash + skills only:** `/team-feedback` + 2 auto-triggering skills only. No background capture, no token. **Requires** your `claude.ai` Notion connector reaches the Nazca workspace (or an admin has shared the Feedback DB with your personal connector). Power-user flag: `./install.sh --no-hooks`.

Mode 1 prompts for:
- `NAZCA_NOTION_TOKEN` — integration token (Notion → Settings → Connections in the Nazca workspace; share the Feedback DB with the integration)
- `NAZCA_FEEDBACK_DB_ID` — defaults to `e3213e6f-954a-4211-9837-8e1fffe01786`
- `NAZCA_FEEDBACK_USER` — display name (e.g., "Loren") for the row's `User` field
- `NAZCA_FEEDBACK_TRANSCRIPT` — `full` / `metadata` / `off`

Mode 1 also registers the `notion-nazca` MCP server, wires the SessionEnd hook in `settings.json`, installs the daily cron via launchd (`~/Library/LaunchAgents/com.nazca.feedback.daily.plist`), and runs the **tracer suite** to verify every integration surface against real infrastructure — install fails loudly if any integration is broken.

---

## Architecture

```
USER-FACING (slash + skills, in-session)         ASYNC CAPTURE (hooks + cron)
────────────────────────────────────────         ─────────────────────────────────
/team-feedback ─┐                                SessionEnd hook ─┐
capturing-feedback ─┤                            Daily 4am cron ──┤
logging-this-conv ──┼─→ Notion MCP ─→ DB ←──────────────────────┴── lib/feedback-capture.sh
                                                                      │
                                                                      ├─ lib/conversation-extract.py
                                                                      │  (drops tool ceremony)
                                                                      ├─ lib/notion.sh
                                                                      │  (POST + redaction + validator)
                                                                      └─ lib/state.sh
                                                                         (per-sid idempotency)
```

Async capture: hook OR cron (whichever fires first per session) → conversation-only extract → redaction → POST to Notion. State file tracks `(sid → captured_mtime)` so re-fires are idempotent.

---

## Tests

```
tests/run-qa.sh                # 37 unit cases: state CRUD, redaction, validator, capture lib, schema, install
tests/tracers/00-run-all.sh    # 6 integration tracers: real Notion API, real launchd, real auth
tests/tracers/MANUAL-CHECKS.md # 6 manual verifications for interactive-only surfaces
```

The tracer suite auto-runs when the master installer is run in Mode 1. Install fails (exit 3) if any tracer fails. The unit suite (`tests/run-qa.sh`) is run manually by maintainers, not at install time.

---

## Files

| Path | Purpose |
|---|---|
| `lib/feedback-capture.sh` | Single capture function; used by hook + cron |
| `lib/notion.sh` | API helpers + redaction + payload validator |
| `lib/state.sh` | Per-sid capture-tracking state file |
| `lib/conversation-extract.py` | Drops tool ceremony, keeps conversation |
| `hooks/feedback-session-end.sh` | SessionEnd wrapper |
| `bin/capture-stale-sessions.sh` | Daily cron entry |
| `bin/setup-notion-db.sh` | Idempotent schema setup (admin runs once) |
| `bin/admin/wipe-feedback-db.sh` | Destructive wipe with `--confirm` (admin-only, NOT distributed) |
| `bin/admin/summarize-pending.md` | `/summarize-pending` admin slash body (admin-only, NOT distributed) |
| `commands/team-feedback.md` | `/team-feedback` slash body |
| `skills/capturing-feedback/SKILL.md` | Auto-triggers on friction signals |
| `skills/logging-this-conversation/SKILL.md` | Auto-triggers on "log this" intent |
| `notion/schema.json` | Canonical DB schema (source of truth) |
| `launchd/com.nazca.feedback.daily.plist` | Daily 4am cron template |

---

## Admin tools (not distributed via `install.sh`)

These live in the git checkout. Admins run them from there:

```bash
# One-time DB setup or schema update:
bash bin/setup-notion-db.sh

# Wipe all rows in the live DB (destructive — guarded by --confirm):
bash bin/admin/wipe-feedback-db.sh --confirm

# Summarize pending rows: copy bin/admin/summarize-pending.md to your
# ~/.claude/commands/ for the duration of the run, then remove.
```

---

## Lessons baked into v2.2

v1 → v2 → v2.2 each had production bugs that became architectural rules:

- **No `claude --print` calls inside hooks** (recursion loop). Hook scripts are pure file-I/O + curl + jq + python3.
- **Notion DB schema lives in `notion/schema.json`**; setup is `PATCH /v1/data_sources/<id>` (never `POST /v1/databases` — silently drops properties).
- **Two MCP auth paths supported** — `notion-nazca` (token-backed) and `claude_ai_Notion` (per-user OAuth). Slash + skills work with either.
- **Tracer suite gates install** — every integration surface validated against real infrastructure before install completes. Auth boundary bugs caught in seconds, not hours.
- **Conversation-only capture** — drops tool ceremony from transcript. Smaller, more focused, more useful for "what skills do people need" analysis.
- **Per-sid idempotency** — state file tracks `(sid → captured_mtime)`. Re-firing on same file is a no-op until mtime changes.

---

## Reference

- Plan history: `~/.claude-legrand/plans/streamed-beaming-wombat.md`
- Memory entries (lessons): `~/.claude-legrand/projects/-Users-lorenstoddard/memory/feedback_*.md`
- Tracer-bullet methodology skill: `~/.claude-legrand/skills/tracer-bullet-first/SKILL.md`
