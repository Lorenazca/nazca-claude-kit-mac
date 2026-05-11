# Notion integration token — admin guide

This doc covers the Notion integration token used by **Mode 1** (`./install.sh --with-hooks`) of the Feedback Kit. Mode 2 (slash + skills only) does NOT need this token — it uses the user's own claude.ai Notion connector.

If you're a regular team member, you don't need to read this. Skip to the root README.

---

## Who creates the token

**One admin per team** owns the integration token. Recommended:

| Team | Admin role |
|---|---|
| Technical / ML | The kit author (ML Trainee) |
| Finance / Investment | IT/Ops lead |

The admin is also responsible for sharing the Feedback DB with the integration, rotating the token if it leaks, and revoking it when a team member leaves.

---

## How to create it

1. Notion → **Settings** → **Connections** → **Develop or manage integrations**
2. Click **New integration**
3. Workspace: pick the one that owns the Feedback DB (e.g. `nazcavc`)
4. Name: `Nazca Feedback Kit` (or any descriptive name — only the token matters)
5. Capabilities: **Read content, Update content, Insert content** (no other scopes needed)
6. **Internal integration** — not a public OAuth integration
7. Copy the `ntn_…` secret. Treat it like a password.

Then in Notion's UI, open the Feedback DB → ⋯ menu → **Connections** → **Connect to** → pick the integration you just created. Without this step the token will get `404 not found` on every call.

---

## What scopes the token has

By design, the Feedback Kit token is scoped to **only the Feedback DB**. Even though Notion integrations grant "Read content / Update content / Insert content" capabilities at the workspace level, the integration is only connected to one page (the Feedback DB), so it cannot read or write anything else in the workspace.

If the token leaks: an attacker can read existing feedback rows, write new rows, or trash existing rows in that one DB. They cannot touch any other Notion page, DB, or user data. **Revoke at Notion → Settings → Connections → ⋯ → Revoke.**

---

## Where it lives

The token is stored at `${CLAUDE_CONFIG_DIR:-~/.claude}/secrets/nazca-feedback.env` with `chmod 600`:

```
export NAZCA_NOTION_TOKEN="ntn_..."
export NAZCA_FEEDBACK_DB_ID="e3213e6f-954a-4211-9837-8e1fffe01786"
export NAZCA_FEEDBACK_USER="<display-name>"
export NAZCA_FEEDBACK_TRANSCRIPT="full"
```

Admin tools (`bin/setup-notion-db.sh`, `bin/admin/wipe-feedback-db.sh`) source this file or accept `NAZCA_NOTION_TOKEN` from the environment. The user-facing installer creates and populates the file when Mode 1 is selected.

---

## Rotation policy

**Default cadence:** rotate yearly, or immediately when:
- A team member with admin access leaves
- The token is suspected leaked (committed to git, posted in Slack, screenshared, etc.)
- Notion notifies of a security event

**How to rotate without downtime:**

1. Create a new internal integration in Notion (don't revoke the old one yet)
2. Share the Feedback DB with the new integration
3. Each Mode 1 user opens `~/.claude/secrets/nazca-feedback.env`, replaces the `NAZCA_NOTION_TOKEN` value, saves. No installer re-run needed — hooks pick up the new token on next fire.
4. Wait ~24h to confirm hooks and the daily cron are working with the new token (check `~/.claude/logs/feedback-hook.log` and `feedback-cron.log`).
5. Revoke the old integration in Notion.

For a small team (≤10 admins), it's fine to just revoke the old token immediately and have everyone re-run `./install.sh --with-hooks`. The installer reuses existing secrets but prompts for any value that isn't there, so deleting the token line in the env file and re-running will prompt for the new one.

---

## What happens when the token expires or is revoked

Notion tokens don't expire on a schedule, but revocation is immediate. After revocation:

- `hooks/feedback-session-end.sh` → calls `lib/feedback-capture.sh` → curl returns `401 Unauthorized` → script logs `notion: POST /v1/pages -> HTTP 401` to `~/.claude/logs/feedback-hook.log` → exits non-zero. The hook is `async: true` in `settings.json`, so the Claude Code session is NOT blocked. User experiences nothing.
- `bin/capture-stale-sessions.sh` (daily cron) → same — logs to `~/.claude/logs/feedback-cron.log`, no user-visible impact.
- `mcp__notion-nazca__*` calls in slash + skills → return `401`. The skill error guidance tells the user to fall back to `mcp__claude_ai_Notion__notion-create-pages`. If they have that connector wired up, no rollout interruption.

**Detection:** the admin should `tail ~/.claude/logs/feedback-hook.log ~/.claude/logs/feedback-cron.log` periodically, or grep for `HTTP 401` / `HTTP 403`.

---

## Recovery procedure (token lost or compromised)

1. **Revoke immediately** at Notion → Settings → Connections → find the integration → ⋯ → Revoke.
2. Create a new integration, share the Feedback DB with it, copy the new `ntn_…`.
3. Notify Mode 1 users (Slack / email):
   ```
   Nazca Feedback Kit token rotated. To update on your machine:

     sed -i.bak 's|^export NAZCA_NOTION_TOKEN=.*|export NAZCA_NOTION_TOKEN="ntn_NEW_TOKEN_HERE"|' ~/.claude/secrets/nazca-feedback.env

   No Claude Code restart needed. Verify with:
     tail -1 ~/.claude/logs/feedback-hook.log
   on your next session end.
   ```
4. Optional: run `bash bin/admin/wipe-feedback-db.sh --confirm` if the compromised period included rows that should be purged.

---

## Audit trail

The integration token is purely a write/update credential — Notion does not log per-token access. To audit who has installed Mode 1: each row written by the hooks has `Source` = `auto-session-end` or `auto-daily-cron` and a `User` field populated from `NAZCA_FEEDBACK_USER` (or `$USER` if unset). Query the Feedback DB filtering on `Source = auto-*` to see which users have hooks active.
