# Claude Code Feedback Kit — Overview

**A lightweight tool that lets the team capture how they're using Claude Code, so we can see what's working, what's not, and where to focus.**

---

## Why

We're rolling out Claude Code to a mostly non-technical team. We won't know what's actually useful, what's frustrating, or what people are doing with it unless we can see real signal. Asking people to file tickets or fill in surveys won't work — they're busy, and the friction kills the data.

This kit captures feedback four ways, all writing to one Notion database. Most of it is automatic or one-keystroke voluntary, in English or Spanish depending on the user.

---

## What it captures

| Mechanism | When it fires | Effort from user |
|---|---|---|
| **Voluntary** (`/team-feedback`) | User types a slash command | One command, 3 short questions, 30 seconds |
| **Proactive (skill)** | Claude detects friction in conversation (confusion, retries, frustration) and offers to capture | One "yes" + 3 short questions |
| **Auto session-end** *(optional)* | Claude Code session ends | Zero — runs in background |
| **Auto every-10-prompts** *(optional)* | Every 10th user prompt mid-session | Zero — runs in background |

**Captured:** session metadata, the user's prompts to Claude, voluntary feedback (with sentiment + language).

**NOT captured:** file contents, Claude's responses, anything outside Claude Code.

---

## How it works

The two voluntary/proactive mechanisms (the ones most people will use) write to Notion via each user's own claude.ai Notion connector. **No tokens, no shared secrets, no per-user setup beyond connecting Notion once.** Each user's posts show up attributed to them.

The two automatic mechanisms (optional) run as background scripts and need a Notion integration token. We'll can decide to enable these for users who explicitly opt in.

---

## Deployment status

- ✅ Kit built, tested end-to-end against a staging database on personal Notion
- ✅ Bilingual (English + Spanish) throughout
- ✅ Polite error handling for first-time users
- ✅ One-command installer with default (no-secret) and full (`--with-hooks`) modes
- ⏳ **Waiting on:** Nazca admin to (a) create the Feedback database in the Nazca workspace, (b) share it with the workspace so all team members can write, (c) provide an integration token if we want the optional automatic hooks

Once those three are done, swapping over takes one command (`./bin/swap-ds-id.sh <new-id>`) and the kit ships to the team via tarball or Slack.

---

## What we'd want from you

1. **Approval to proceed** with rollout once the database is set up.
2. A decision on whether to enable the optional automatic hooks team-wide. They give richer signal (mid-session snapshots, duration, prompts being run) but require a one-time token setup and capture a bit more data. Voluntary + proactive alone covers ~70% of the value.
3. Anyone you want CC'd on the database for review access.

---

## Timeline

- Kit is shippable today (against staging) for a 1-2 person test
- Full team rollout: same day we complete the 3 prerequisites above
