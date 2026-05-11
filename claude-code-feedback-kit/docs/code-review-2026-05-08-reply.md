# Reply to code review (2026-05-08)

**Reviewer:** Dan, Nazca
**Reviewer's file:** `feedback-kit-review.md` (shared 2026-05-08)
**Verdict received:** APPROVED TO INSTALL, no blockers
**This reply written:** 2026-05-11

Thanks Dan. v2.3 lands most of your recommendations. Three items we're handling differently than recommended — reasoning below — and two info items just need confirmation.

---

## What v2.3 ships

| # | Finding | Action | Where |
|---|---|---|---|
| M1 | No `--uninstall` path | `./install.sh --uninstall` flag added; full uninstall checklist in root README | `install.sh`, `README.md` |
| L4 | `notion_post_chunked_blocks` dead code | Removed from `lib/notion.sh` | `lib/notion.sh` |
| L5 | Fragile MCP fallback name | Added explicit `/mcp` verification guidance to all three model-facing files (SKILL.md ×2, team-feedback.md) — covers Cowork/Factory UUID-prefixed connectors | `skills/*`, `commands/team-feedback.md` |
| L6 | Token rotation undocumented | New `docs/token-management.md` — creation, scopes, rotation policy, recovery procedure, audit trail | `docs/token-management.md` |
| I8 | Admin per team undocumented | Added "Team admin" section to root README pointing at token-management.md | `README.md` |

Also bundled into v2.3 (not in your review but related): consolidated the two installers (root `install.sh` + `claude-code-feedback-kit/install.sh`) into a single master at the repo root. The kit subdir is now a module reference, no installer of its own. This shipped in commit `9c8a9ba` ahead of v2.3 — you may want to re-test against the new layout. Install command is now `./install.sh --no-hooks` from the repo root (was `./claude-code-feedback-kit/install.sh --no-hooks`). Updates to your "Communication Template" rollout doc reflect this.

Phase 2 (Nazca workspace skills) also gained idempotent per-skill skip — re-running the installer doesn't overwrite a user's customized skill dir.

---

## Pushback / disagreements

### M2 — Default `NAZCA_FEEDBACK_TRANSCRIPT=full` (kept as-is)

Your concern: "captures user prompts + assistant text verbatim; in VC context, conversations include deal names, LP references, term sheet details."

**We're keeping `full` as the default.** Reasoning:

- "Conversation-only" capture (the `full` mode) is already a privacy-aware reduction. It drops tool ceremony, tool results, file contents read by tools, and anything outside Claude Code. What remains is the user's intent + the assistant's text response — which is what we need for the actual analysis goal: "what skills do people need? where are people getting stuck?"
- The `metadata`-only mode strips out exactly the signal we want. We could collect 1,000 metadata rows and learn nothing about *what people were trying to do*.
- For genuinely sensitive sessions, `metadata` and `off` are still one env var away — `NAZCA_FEEDBACK_TRANSCRIPT=off` in `~/.claude/secrets/nazca-feedback.env` no-ops the hooks while leaving slash + skills working.
- Baseline secret redaction is always-on regardless of mode (tokens, API keys, JWTs, etc.) — so a token accidentally pasted into a prompt is scrubbed before write.

We're treating this as an opt-out, not opt-in, decision deliberately. Finance team admin can override at rollout if they prefer (set `NAZCA_FEEDBACK_TRANSCRIPT=metadata` in the env file before users see the kit).

### M3 — Windows incompatibility (handled by separate repo)

You flagged: "Windows machines: not supported until v2.3."

Status: a separate **`Lorenazca/nazca-claude-kit-windows`** repo exists for the Windows port. A handoff doc (`HANDOFF.md`) has been prepared for the Windows engineer covering everything that changed in v2.3 + Windows-specific deltas (Task Scheduler instead of launchd, `%APPDATA%` instead of `~/.claude/`, etc.). The Mac repo's README now cross-links to the Windows repo.

So no work on this Mac repo for Windows support — handled by parity work in the Windows repo.

### L7 — 4am cron has no timezone config (intentional, doc-only)

Your concern: "Users in different timezones get different effective UTC times."

This is intentional. Each user gets captures of *their own day's sessions* in *their own local time*. There's no DB-side scheduling requirement that all users fire simultaneously, and many users' machines are off overnight anyway (the cron simply doesn't fire then — caught on next session-end hook instead). 4am-local-time is fine and arguably more correct than 4am-UTC.

Documented as a note in `bin/capture-stale-sessions.sh` header comment so future maintainers don't "fix" it.

---

## Info confirmations

### I9 — `NOTION_API_VERSION = "2025-09-03"` is real, not aspirational

Confirmed against Notion's API changelog: `2025-09-03` is the real API version that introduced **data sources** (the new abstraction that replaced the old "database" concept for multi-source/linked databases). The kit relies on data-source endpoints (`/v1/data_sources/<id>`, `parent.data_source_id` on page create), so this version is required, not aspirational.

No action needed.

---

## What we'd still love your eyes on for v2.3

1. **Uninstall flow** — please run `./install.sh --uninstall` (or `--uninstall --yes`) after a fresh Mode 1 install on a test machine. Should report each removal step, end with "Uninstalled N items." Re-running should be a no-op.
2. **Token management runbook** — `claude-code-feedback-kit/docs/token-management.md`. We'd value a sanity check on the rotation procedure and the audit-trail recommendation.
3. **The new single-installer rollout instructions** — could you update your "Communication Template" section in `feedback-kit-review.md` to use `./install.sh --no-hooks` from the repo root? Old path no longer exists.

Thanks again — this review made the kit better.
