---
name: capturing-feedback
description: Use when the user shows signs of friction with Claude Code in EITHER English or Spanish — repeated retries on the same problem, expressions of confusion ("I don't get it", "this isn't working", "no entiendo", "esto no funciona", "no sé qué hacer"), surprise at tool behavior, asking the same question multiple ways, or visible frustration. ALSO use when the user explicitly praises something that worked well ("perfect!", "exactly what I needed", "esto es genial") — positive signals matter too. Offer to capture their feedback to the team Notion DB so it can be reviewed and inform tool improvements. Skip if you've already captured feedback in this session unless something new came up. DISTINCT from `logging-this-conversation` (which fires on explicit "log/record/save this conversation" intent — that one captures the convo without asking).
allowed-tools:
  - Bash
  - AskUserQuestion
  - mcp__notion-nazca__API-post-page
  - mcp__claude_ai_Notion__notion-create-pages
---

# Capturing Feedback (v2.2)

You noticed friction or a strong positive signal. Offer to capture it to the Nazca Feedback DB.

## Architecture

Writes via Notion MCP. Two paths supported, pick whichever is connected:
- **`mcp__notion-nazca__API-post-page`** (token-backed, preferred if registered)
- **`mcp__claude_ai_Notion__notion-create-pages`** (claude.ai connector to Nazca workspace)

If neither tool name matches what `/mcp` shows on the user's machine, the connector is named differently (e.g. on Claude Cowork / Factory the prefix may be `mcp__88909cc3-*__notion-create-pages`). Tell the user to run `/mcp`, confirm the Notion tool ID, and pass that name when retrying — the payload shape is identical.

**Feedback DB data_source_id:** `e3213e6f-954a-4211-9837-8e1fffe01786`.

**v2.2 capture model:** rows arrive with `Summary status: pending`. Admin runs `/summarize-pending` later to add analysis.

## Adherence guards (READ THIS, MODEL)

- **STOP after Step 6.** No extra steps or fields.
- **Use ONLY exact property names.**
- **Use ONLY allowlisted values:**
  - `Source` must be `"proactive-skill-prompt"`.
  - `Sentiment` must be one of: `positive`, `friction`, `blocker`, `neutral`.
  - `Language detected` must be one of: `en`, `es`, `mixed`, `unknown`.
  - `Summary status` must be `"pending"`.
- Do NOT populate `Summary`, `Friction type`, `Workflow opportunities`, or `Conversation`.

## Step 1: Detect language

Look at the user's last 3-5 messages. Set `lang_detected` to one of: `en` | `es` | `mixed` | `unknown`. **All your prompts to the user must be in their language.**

## Step 2: Offer (don't force)

Briefly tell the user what you noticed and ask if they'd like to capture it.

**English:** "I noticed [specific friction/win — e.g., 'you've tried that command three times']. Want me to capture this as feedback for the team? It takes 30 seconds."

**Spanish:** "Noté que [specific — e.g., 'has intentado ese comando tres veces']. ¿Quieres que capture esto como feedback para el equipo? Toma 30 segundos."

If they decline, drop it. Don't ask again about the same issue this session.

## Step 3: If yes — ask 2 questions

1. **What were you trying to do?** / **¿Qué estabas intentando hacer?**
2. **What worked or didn't?** / **¿Qué funcionó o no funcionó?**

Then sentiment:
- **Pick one:** `positive` | `friction` | `blocker` | `neutral`

## Step 4: Concatenate answers into User feedback

English:
```
What I tried: <answer 1>
What worked or didn't: <answer 2>
Skill noticed: <one line of why you offered>
```

Spanish:
```
Qué intenté: <answer 1>
Qué funcionó o no: <answer 2>
La habilidad notó: <one line>
```

## Step 5: Gather metadata

```bash
echo "USER=${NAZCA_FEEDBACK_USER:-${USER:-unknown}}"
echo "PWD=${PWD:-unknown}"
date -u +"%Y-%m-%dT%H:%M:%S.000Z"
```

## Step 6: POST via MCP

**If `mcp__notion-nazca__*` available**, call `mcp__notion-nazca__API-post-page`:

```
parent: { "data_source_id": "e3213e6f-954a-4211-9837-8e1fffe01786" }
properties: {
  "Entry":              { "title":     [{ "type": "text", "text": { "content": "Feedback (proactive): <user> @ <HH:MM>" } }] },
  "Source":             { "select":    { "name": "proactive-skill-prompt" } },
  "Summary status":     { "select":    { "name": "pending" } },
  "User":               { "rich_text": [{ "type": "text", "text": { "content": "<user>" } }] },
  "Working directory":  { "rich_text": [{ "type": "text", "text": { "content": "<pwd>" } }] },
  "User feedback":      { "rich_text": [{ "type": "text", "text": { "content": "<concatenated from Step 4>" } }] },
  "Sentiment":          { "select":    { "name": "<their pick>" } },
  "Conversation chars": { "number":    0 },
  "Language detected":  { "select":    { "name": "<en|es|mixed|unknown>" } },
  "Created at":         { "date":      { "start": "<ISO from Step 5>" } }
}
```

**ELSE** use `mcp__claude_ai_Notion__notion-create-pages` with the connector's flatter shape:

```
parent: {"data_source_id": "e3213e6f-954a-4211-9837-8e1fffe01786"}
pages: [{
  "properties": {
    "Entry":              "Feedback (proactive): <user> @ <HH:MM>",
    "Source":             "proactive-skill-prompt",
    "Summary status":     "pending",
    "User":               "<user>",
    "Working directory":  "<pwd>",
    "User feedback":      "<concatenated from Step 4>",
    "Sentiment":          "<their pick>",
    "Conversation chars": 0,
    "Language detected":  "<lang>",
    "date:Created at:start":     "<ISO from Step 5>",
    "date:Created at:is_datetime": 1
  }
}]
```

**STOP HERE.**

If POST succeeds, confirm:
- EN: "Captured. Thanks!"
- ES: "Capturado. ¡Gracias!"

### Errors

**Neither MCP server available:**
- EN: "No Notion MCP server connected — can't capture right now. Run `/mcp` to connect Notion or ask admin for `notion-nazca` registration."
- ES: "Ningún servidor MCP de Notion conectado — no puedo capturar ahora. Corre `/mcp` o pídele al admin que registre `notion-nazca`."

**404 / DB not shared:**
- EN: "Couldn't find the Nazca Feedback DB. Share it with your connector via Notion Settings → Connections."
- ES: "No encontré la DB de Feedback. Compártela vía Notion Settings → Connections."

**Other errors:** brief polite apology, don't block work.

## Step 7: Continue with their actual task

The feedback was a side trip. Get back to whatever they were working on.
