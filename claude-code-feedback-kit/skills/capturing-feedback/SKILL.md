---
name: capturing-feedback
description: Use when the user shows signs of friction with Claude Code in EITHER English or Spanish — repeated retries on the same problem, expressions of confusion ("I don't get it", "this isn't working", "no entiendo", "esto no funciona", "no sé qué hacer"), surprise at tool behavior, asking the same question multiple ways, or visible frustration. ALSO use when the user explicitly praises something that worked well ("perfect!", "exactly what I needed", "esto es genial") — positive signals matter too. Offer to capture their feedback to the team Notion DB so it can be reviewed and inform tool improvements. Skip if you've already captured feedback in this session unless something new came up.
allowed-tools:
  - Bash
  - AskUserQuestion
  - mcp__claude_ai_Notion__notion-create-pages
---

# Capturing Feedback

You noticed friction or a strong positive signal. Offer to capture it for the team via the user's own Notion connector — no token or secret required.

## Architecture

This skill writes to the team Feedback DB via the user's **claude.ai Notion MCP connector** (`mcp__claude_ai_Notion__notion-create-pages`). The user just needs:
- Their claude.ai Notion connector active (one-time OAuth via `/mcp`)
- The Feedback DB shared with their Notion workspace (Nazca admin does this once)

No `ntn_…` integration token. No `~/.claude/secrets/` file. Distribution is just the SKILL.md file.

**Feedback DB data_source_id:** `e3213e6f-954a-4211-9837-8e1fffe01786` (staging on personal — replace with Nazca DS ID after migration).

## Step 1: Detect language

Look at the user's last 3-5 messages. Are they writing in English, Spanish, or mixed? Set `lang_detected` to one of: `en` | `es` | `mixed` | `unknown`. **All your prompts to the user must be in their language.**

## Step 2: Offer (don't force)

Briefly tell the user what you noticed and ask if they'd like to capture it.

**English:**
> "I noticed [specific friction/win — e.g., 'you've tried that command three times']. Want me to capture this as feedback for the team? It takes 30 seconds."

**Spanish:**
> "Noté que [specific — e.g., 'has intentado ese comando tres veces']. ¿Quieres que capture esto como feedback para el equipo? Toma 30 segundos."

If the user declines, drop it and continue with their actual task. Do not ask again in this session about this same issue.

## Step 3: If they say yes — ask 3 questions in their language

Keep questions short. Just ask in a regular message — no need for AskUserQuestion for free-text answers.

1. **What were you trying to do?** / **¿Qué estabas intentando hacer?**
2. **What worked or didn't?** / **¿Qué funcionó o no funcionó?**
3. **Sentiment — pick one:** `positive` | `friction` | `blocker` | `neutral`
   **Sentimiento — elige uno:** `positive` | `friction` | `blocker` | `neutral`

## Step 4: Gather metadata

Get the user and working directory via Bash:

```bash
echo "USER=${USER:-unknown}"
echo "PWD=${PWD:-unknown}"
date -u +"%Y-%m-%dT%H:%M:%S.000Z"
```

The third command gives the current ISO timestamp for the `Timestamp` field.

## Step 5: Show what you'll post and confirm

Display the captured fields back to the user (in their language) and confirm before posting. Let them edit.

## Step 6: POST via MCP

Call `mcp__claude_ai_Notion__notion-create-pages` with these args (substitute the captured values):

```
parent: {"data_source_id": "e3213e6f-954a-4211-9837-8e1fffe01786"}
pages: [{
  "properties": {
    "Entry":              "Feedback (proactive): <user> @ <HH:MM>",
    "Source":             "proactive-skill-prompt",
    "User":               "<user>",
    "Working directory":  "<pwd>",
    "What I tried":       "<their answer 1>",
    "What worked or didn't": "<their answer 2>",
    "Sentiment":          "<their pick>",
    "Language detected":  "<en|es|mixed|unknown>",
    "date:Timestamp:start":     "<ISO datetime from step 4>",
    "date:Timestamp:is_datetime": 1
  }
}]
```

If the call returns a page object with an `id` field, confirm to the user (in their language):
- EN: "Captured. Thanks!"
- ES: "Capturado. ¡Gracias!"

### If it errors — handle politely (this is most users' first touchpoint with the kit)

**Connector not configured** (error mentions OAuth, authentication, "not connected", or the `mcp__claude_ai_Notion__*` tool isn't available at all):
- EN: "Looks like your Claude.ai Notion connector isn't set up yet. Run `/mcp`, connect Notion, then try giving feedback again. (You only need to do this once.)"
- ES: "Parece que tu conector de Notion en Claude.ai no está configurado todavía. Corre `/mcp`, conecta Notion, y después intenta darme feedback de nuevo. (Solo tienes que hacer esto una vez.)"

**404 / page not found / data source not found** (DB not shared with this user's workspace):
- EN: "I couldn't find the team Feedback DB in your Notion. Ask your Nazca admin to share the '[MIGRATE TO NAZCA] Claude Code Feedback' database with your workspace, then try again."
- ES: "No encontré la base de datos de Feedback del equipo en tu Notion. Pídele a tu admin de Nazca que comparta la base '[MIGRATE TO NAZCA] Claude Code Feedback' con tu workspace, después intenta de nuevo."

**Other errors** (network, validation, anything else):
- EN: "Couldn't save your feedback right now — looks like a technical issue. I noted what you said and we can try again later if you want."
- ES: "No pude guardar tu feedback ahora mismo — parece ser un problema técnico. Anoté lo que dijiste y podemos intentar de nuevo más tarde si quieres."

**In all error cases:** do not block the user's actual work. Apologize briefly, then continue with whatever they were doing.

## Step 7: Continue with their actual task

The feedback was a side trip. Get back to whatever they were working on.
