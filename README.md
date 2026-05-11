# Nazca Claude Code Kit (macOS)

The full toolkit for Nazca team members using Claude Code: feedback capture, financial/investment/data analysis skills, EDGAR MCP, and reference docs. One installer.

El kit completo de Claude Code para el equipo de Nazca: captura de feedback, skills de análisis financiero/inversión/datos, MCP de EDGAR, y documentación de referencia. Un solo instalador.

> **Windows users:** this repo is macOS-only (Mode 1 uses launchd, which doesn't exist on Windows). The Windows port lives at [`Lorenazca/nazca-claude-kit-windows`](https://github.com/Lorenazca/nazca-claude-kit-windows) and uses Task Scheduler instead of launchd. Mode 2 (slash + skills, no hooks) works on either platform regardless.

## Team admin

Each team designates **one admin** who owns the Notion integration token, runs the admin tools (`bin/setup-notion-db.sh`, `bin/admin/*`), and handles token rotation. Suggested: ML Trainee author for Technical, IT/Ops lead for Finance. See [`claude-code-feedback-kit/docs/token-management.md`](claude-code-feedback-kit/docs/token-management.md) for the full admin runbook.

---

## What's inside

| Path | What it is |
|---|---|
| `claude-code-feedback-kit/` | Source files for the feedback kit (slash + skills + optional hooks/cron). Module reference; no installer of its own. |
| `nazca-skills/` | Four project-scoped skills that load when Claude is started from `~/Nazca/` |
| `nazca-mcp/edgartools.json.template` | EDGAR (SEC filing data) MCP server config |
| `docs/solid-tracer-bullet/` | SOLID principles + Tracer Bullet methodology reference docs |
| `install.sh` | **Single master installer.** Drives all four phases below. |

---

## Install

**Prerequisites** (the installer will check these and tell you what's missing):

| Tool | macOS install | Why we need it |
|---|---|---|
| Claude Code | https://claude.com/claude-code | Hosts everything |
| Homebrew | `/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"` | Package manager (macOS) |
| `jq` | `brew install jq` | Required for Mode 1 hooks; otherwise nice-to-have |
| `uv` | `curl -LsSf https://astral.sh/uv/install.sh \| sh` | Runs the EDGAR MCP server (Claude Code path only) |
| `node` + `npm` | `brew install node` | Optional — for Smithery skill installs (we ship bundled, so not strictly required) |
| `python3` | `brew install python@3.11` | Some skills use Python; required for Mode 1 hooks |
| Claude.ai Notion connector | inside Claude Code: `/mcp` → connect Notion | Lets `/team-feedback` post via your account. Must reach the Nazca workspace (nazcavc) |

**Run:**
```bash
tar -xzf nazca-claude-kit.tar.gz
cd nazca-claude-kit
./install.sh
```

The installer will prompt:

1. **Feedback Kit mode** — pick `[1]` (with hooks + daily cron) or `[2]` (slash + skills only, no token). Skip with `--with-hooks` or `--no-hooks`.
2. If you picked Mode 1: Notion integration token, Feedback DB data_source_id (default fine), display name, transcript mode (`full` / `metadata` / `off`).
3. Your name + email — for SEC EDGAR identification (their requirement).

Then **restart Claude Code** so it picks up the new commands + skills.

### Idempotent re-runs

Re-running `./install.sh` does the right thing automatically:

- **Feedback Kit slash + skills**: always refreshed (canonical upgrade path).
- **Feedback Kit Mode 1 secrets** (`~/.claude/secrets/nazca-feedback.env`): existing token / user / transcript values are reused silently; you only get prompted for any value that isn't there yet.
- **Nazca workspace skills** (Phase 2): each skill is checked individually. If `~/Nazca/.claude/skills/<skill>/` already exists, it's left alone — your customizations are not overwritten. Delete the dir to force a fresh install.
- **EDGAR `~/Nazca/.mcp.json`** (Phase 3): skipped if it exists. Delete it to reconfigure.
- **SOLID docs** (Phase 4): skipped if the directory exists.

---

## After install — what's where

**User-level (`~/.claude/`)** — loads in EVERY Claude Code session:
- `/team-feedback` slash command
- `capturing-feedback` skill (auto-triggers on friction)
- `logging-this-conversation` skill (triggers when you say "log this" / "record this")
- Mode 1 only: SessionEnd hook + daily 4am launchd cron (auto-capture)

**Nazca-scoped (`~/Nazca/.claude/skills/`)** — only loads when you `cd ~/Nazca && claude`:
- `analyzing-financial-statements`
- `investment-analysis`
- `ai-data-analyst`
- `statistical-analysis`
- EDGAR MCP server (via `~/Nazca/.mcp.json`)

**Reference docs** at `~/Nazca/Solid and Tracer Bullet Skills/` — open in editor when needed.

---

## Verify it works

After install, restart Claude Code, then run these checks. Each should pass before you call setup done.

### 1. Feedback kit (works in any session)

In any Claude Code session:
```
/team-feedback
```
✓ The 3-question flow should start (English or Spanish, matched to whatever language you've been using). After answering, a row should appear in the **Claude Code Feedback** DB in Nazca Notion.

If it says "Unknown command" → restart didn't take, quit and reopen.

### 2. Nazca skills (require Nazca workspace)

```bash
cd ~/Nazca && claude
```

Then send these test prompts to verify each skill is active:

**Investment Analysis:**
```
Using the investment-analysis skill: in two sentences, explain the margin of
safety concept and why it matters for a VC follow-on decision.
```
✓ Should reference valuation frameworks (Buffett, Marks, etc.) — skill is active.

**Analyzing Financial Statements:**
```
Using the analyzing-financial-statements skill: what's the formula for
return on invested capital (ROIC) and what's a healthy threshold?
```
✓ Should give the formula and a benchmark — skill is active.

**Statistical Analysis:**
```
Using statistical-analysis: when would I use a t-test vs a Mann-Whitney U test?
```
✓ Should explain parametric vs non-parametric assumptions — skill is active.

**AI Data Analyst:**
```
Using the ai-data-analyst skill: give me a one-paragraph approach for
analyzing a portfolio company's monthly revenue cohorts.
```
✓ Should walk through cohort definitions + plotting — skill is active.

### 3. EDGAR MCP (SEC data)

In a Claude session that has EDGAR connected:
```
Using EDGAR, what was Carvana's gross profit margin in their most recent
annual filing?
```
✓ Should return a real number from SEC data, not from training. If it says
"I can't access external data" — the MCP isn't connected (Code: check
`~/Nazca/.mcp.json` exists; Cowork: check the connector shows green dot in
Settings → Integrations).

---

## Troubleshooting

**"/team-feedback" says "Unknown command":** restart Claude Code (slash commands load at session start).

**"Connector not configured":** run `/mcp` and connect Notion (one-time OAuth).

**"Couldn't find the team Feedback DB":** the DB needs to be shared with your Notion workspace by the Nazca admin (one-click via Notion's share menu on the DB), OR your `claude.ai` Notion connector needs to be connected to the **nazcavc** workspace.

**Mode 1 hook not firing:** check `~/.claude/logs/feedback-hook.log` — usually a token issue.

**EDGAR MCP not working in Claude Code:** install `uv` (`curl -LsSf https://astral.sh/uv/install.sh | sh`) and re-run installer. Confirm `~/Nazca/.mcp.json` exists and has your name+email in `EDGAR_IDENTITY`.

**EDGAR MCP not working in Claude Cowork:** Settings → Connectors → confirm the `edgar.tools` connector shows with a green dot. If it doesn't, remove it and re-add via "+ Add custom connector" with URL `https://app.edgar.tools/mcp`.

---

## Uninstall

The kit ships with a built-in uninstaller. From the repo root:

```bash
./install.sh --uninstall          # interactive, prompts before removing
./install.sh --uninstall --yes    # no prompts, scripted use
```

The uninstaller is idempotent (safe to run twice; missing pieces silently skipped) and reports each item it removed. It does NOT touch:
- Nazca workspace skills under `~/Nazca/.claude/skills/`
- EDGAR MCP config at `~/Nazca/.mcp.json`
- SOLID + Tracer Bullet reference docs
- The Notion integration token itself — that stays valid until you revoke it at Notion → Settings → Connections.

After running, **restart Claude Code** so it drops the slash + skills from active sessions.

### Mode 1 only — turn off auto-capture without a full uninstall

If you just want hooks + cron to stop firing but keep `/team-feedback` + skills working: set `NAZCA_FEEDBACK_TRANSCRIPT=off` in `~/.claude/secrets/nazca-feedback.env`.

### What `--uninstall` removes (for the curious)

In `${CLAUDE_CONFIG_DIR:-~/.claude}/`:
- `commands/team-feedback.md`
- `skills/capturing-feedback/`, `skills/logging-this-conversation/`
- `hooks/feedback-*.sh` (current + legacy filenames)
- `lib/feedback-capture.sh`, `state.sh`, `notion.sh`, `conversation-extract.py`
- `bin/capture-stale-sessions.sh`
- `notion/schema.json`, `state/feedback-capture.json`
- `logs/feedback-hook.log`, `logs/feedback-cron.log`
- `secrets/nazca-feedback.env`
- Strips `feedback-*` hook wirings from `settings.json` (writes a `.bak.uninstall.<timestamp>` first)

Also:
- Unloads + removes `~/Library/LaunchAgents/com.nazca.feedback.daily.plist`
- Runs `claude mcp remove notion-nazca --scope user`

### Manual fallback (only if `--uninstall` isn't an option)

If you can't run the installer (e.g. lost the git clone), the operations above are all individually runnable from a shell — the bullet list IS the checklist. An assistant in Claude Code can read this section and walk you through each step interactively.
