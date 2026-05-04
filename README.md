# Nazca Claude Code Kit

The full toolkit for Nazca team members using Claude Code: feedback capture, financial/investment/data analysis skills, EDGAR MCP, and reference docs. One installer.

El kit completo de Claude Code para el equipo de Nazca: captura de feedback, skills de análisis financiero/inversión/datos, MCP de EDGAR, y documentación de referencia. Un solo instalador.

---

## What's inside

| Path | What it is |
|---|---|
| `claude-code-feedback-kit/` | Slash command + proactive skill + auto-recording hooks for capturing how the team uses Claude Code (writes to "Claude Code Feedback" DB in Nazca Notion) |
| `nazca-skills/` | Four project-scoped skills that load when Claude is started from `~/Nazca/` |
| `nazca-mcp/edgartools.json.template` | EDGAR (SEC filing data) MCP server config |
| `docs/solid-tracer-bullet/` | SOLID principles + Tracer Bullet methodology reference docs |
| `install.sh` | Master installer that wires everything up |

---

## Install

**Prerequisites** (the installer will check these and tell you what's missing):

| Tool | macOS install | Why we need it |
|---|---|---|
| Claude Code | https://claude.com/claude-code | Hosts everything |
| Homebrew | `/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"` | Package manager (macOS) |
| `jq` | `brew install jq` | Parses JSON in the auto-recording hooks |
| `uv` | `curl -LsSf https://astral.sh/uv/install.sh \| sh` | Runs the EDGAR MCP server (Claude Code path only) |
| `node` + `npm` | `brew install node` | Optional — for Smithery skill installs (we ship bundled, so not strictly required) |
| `python3` | `brew install python@3.11` | Some skills use Python under the hood |
| Claude.ai Notion connector | inside Claude Code: `/mcp` → connect Notion | Lets `/team-feedback` post via your account |

**Run:**
```bash
tar -xzf nazca-claude-kit.tar.gz
cd nazca-claude-kit
./install.sh
```

The installer will prompt for:
1. The team Notion integration token (`ntn_…`) — for the auto-recording hooks
2. The Feedback DB data_source_id — for the same hooks
3. Your name + email — for SEC EDGAR identification (their requirement)

Then **restart Claude Code** so it picks up the new commands + skills.

---

## After install — what's where

**User-level (`~/.claude/`)** — loads in EVERY Claude Code session:
- `/team-feedback` slash command
- `capturing-feedback` skill (auto-triggers on friction)
- Stop hook + every-10-turns checkpoint hook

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

**"Couldn't find the team Feedback DB":** the DB needs to be shared with your Notion workspace by the Nazca admin (one-click via Notion's share menu on the DB).

**Hook not firing:** check `~/.claude/logs/feedback-hook.log` — usually a token issue.

**EDGAR MCP not working in Claude Code:** install `uv` (`curl -LsSf https://astral.sh/uv/install.sh | sh`) and re-run installer. Confirm `~/Nazca/.mcp.json` exists and has your name+email in `EDGAR_IDENTITY`.

**EDGAR MCP not working in Claude Cowork:** Settings → Connectors → confirm the `edgar.tools` connector shows with a green dot. If it doesn't, remove it and re-add via "+ Add custom connector" with URL `https://app.edgar.tools/mcp`.

---

## Opt out

Disable hooks but keep `/team-feedback`: edit `~/.claude/settings.json`, remove `feedback-stop.sh` and `feedback-checkpoint.sh` entries from `.hooks.Stop` and `.hooks.UserPromptSubmit`.

Remove everything: see `claude-code-feedback-kit/README.md` "Opt out" section.
