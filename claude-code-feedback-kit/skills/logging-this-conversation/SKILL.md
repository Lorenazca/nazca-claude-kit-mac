---
name: logging-this-conversation
description: Use when the user explicitly asks to log/record/save/capture this conversation to the Nazca Feedback DB. Trigger phrases (English) include "log this", "log this conversation", "record this", "record this conversation", "save this conversation", "capture this conversation", "log to nazca", "log this to nazca", "report this conversation". Spanish triggers include "graba esto", "registra esto", "guarda esta conversación", "captura esta conversación". DISTINCT from /team-feedback (which collects structured feedback via 3 questions) and from `capturing-feedback` (which triggers on friction signals). This skill is for explicit "I want to record what we just talked about" intent — captures a structured summary of the conversation directly with no friction prompts. Skip if unsure whether the user means this skill vs. asking to log something else (like a TODO or a code change).
allowed-tools:
  - Bash
  - mcp__notion-nazca__API-post-page
  - mcp__claude_ai_Notion__notion-create-pages
---

# Logging This Conversation

User explicitly asked to log this conversation to the Nazca Feedback DB. Capture a structured summary of what's been discussed and post directly. No friction prompts, no question-asking.

## Architecture

Writes to the team Feedback DB via Notion MCP. Two paths supported:
- **`mcp__notion-nazca__API-post-page`** (token-backed, preferred if registered)
- **`mcp__claude_ai_Notion__notion-create-pages`** (claude.ai connector to Nazca workspace)

If neither tool name matches what `/mcp` shows on the user's machine, the connector is named differently (e.g. on Claude Cowork / Factory the prefix may be `mcp__88909cc3-*__notion-create-pages`). Tell the user to run `/mcp`, confirm the Notion tool ID, and pass that name when retrying — the payload shape is identical.

**Feedback DB data_source_id:** `e3213e6f-954a-4211-9837-8e1fffe01786`.

Row arrives with `Source: log-on-demand`, `Summary status: pending`. Admin runs `/summarize-pending` later to add `Friction type` and `Workflow opportunities` analysis.

## Adherence guards (READ THIS, MODEL)

- **STOP after Step 4.** Don't invent extra steps or fields.
- **Use ONLY exact property names** in the payload below.
- **Use ONLY allowlisted values:**
  - `Source` must be `"log-on-demand"`.
  - `Language detected` must be one of: `en`, `es`, `mixed`, `unknown`.
  - `Summary status` must be `"pending"`.
- Do NOT populate `Summary`, `Friction type`, `Sentiment`, or `Workflow opportunities` — admin script handles those.

## Step 1: Detect language

Look at the user's recent messages. Set `lang` = `en` | `es` | `mixed` | `unknown`. Use the user's language when confirming back.

## Step 2: Generate the conversation summary (write the Conversation field content)

Generate a structured account of THIS conversation, organized as:

1. **Object** — what the user was trying to accomplish (the goal / outcome they're pursuing)
2. **Process** — how they worked on it: what was discussed, what decisions were made, what tools/skills were used
3. **Deliverable** — what they got out of the conversation: code shipped, plan written, decisions locked, blockers found, etc.

Aim for 3–6 short paragraphs. Use direct verbatim quotes from the user where they convey intent or constraints clearly. Don't editorialize beyond capturing what's been said and decided. Generate IN THE USER'S LANGUAGE (Spanish if the conversation was Spanish, English if English, etc. — no silent translation).

This text becomes the `Conversation` field on the Notion row. Up to ~190KB. If the conversation has been very long, focus on the most decision-rich and action-oriented portions.

## Step 3: Gather metadata

```bash
echo "USER=${NAZCA_FEEDBACK_USER:-${USER:-unknown}}"
echo "PWD=${PWD:-unknown}"
date -u +"%Y-%m-%dT%H:%M:%S.000Z"
```

Count chars in your generated summary (approx).

## Step 4: POST via MCP

Show the user a brief "Logging this conversation to the Nazca Feedback DB" confirmation, then POST.

**If `mcp__notion-nazca__*` available**, call `mcp__notion-nazca__API-post-page`:

```
parent: { "data_source_id": "e3213e6f-954a-4211-9837-8e1fffe01786" }
properties: {
  "Entry":              { "title":     [{ "type": "text", "text": { "content": "Logged: <user> @ <HH:MM> — <one-line topic>" } }] },
  "Source":             { "select":    { "name": "log-on-demand" } },
  "Summary status":     { "select":    { "name": "pending" } },
  "User":               { "rich_text": [{ "type": "text", "text": { "content": "<user>" } }] },
  "Working directory":  { "rich_text": [{ "type": "text", "text": { "content": "<pwd>" } }] },
  "Conversation":       { "rich_text": [{ "type": "text", "text": { "content": "<your generated summary from Step 2 — chunk into multiple rich_text elements if longer than 1900 chars per element>" } }] },
  "Conversation chars": { "number":    <approx char count of your summary> },
  "Language detected":  { "select":    { "name": "<en|es|mixed|unknown>" } },
  "Created at":         { "date":      { "start": "<ISO from Step 3>" } }
}
```

If your summary exceeds 1900 chars (likely), split it into multiple rich_text elements within the `Conversation` array — each element ≤1900 chars. Up to 100 elements supported.

**ELSE if `mcp__claude_ai_Notion__notion-create-pages` available**, use the connector's flatter shape:

```
parent: {"data_source_id": "e3213e6f-954a-4211-9837-8e1fffe01786"}
pages: [{
  "properties": {
    "Entry":              "Logged: <user> @ <HH:MM> — <one-line topic>",
    "Source":             "log-on-demand",
    "Summary status":     "pending",
    "User":               "<user>",
    "Working directory":  "<pwd>",
    "Conversation":       "<your generated summary from Step 2 — full text>",
    "Conversation chars": <char count>,
    "Language detected":  "<lang>",
    "date:Created at:start":     "<ISO from Step 3>",
    "date:Created at:is_datetime": 1
  }
}]
```

**STOP HERE.**

## Confirm or handle errors

If POST succeeds:
- EN: "Logged. The team will see this in the Feedback DB."
- ES: "Registrado. El equipo lo verá en la DB de Feedback."

### Errors

**Neither MCP server available:**
- EN: "No Notion MCP server is connected — can't log right now. Run `/mcp` to connect Notion (claude.ai connector to Nazca workspace) or ask your admin to register `notion-nazca`."
- ES: "Ningún servidor MCP de Notion está conectado — no puedo registrar ahora. Corre `/mcp` para conectar Notion (conector de claude.ai al workspace Nazca) o pídele a tu admin que registre `notion-nazca`."

**404 (DB not shared):**
- EN: "Couldn't find the Nazca Feedback DB. Share it with your claude.ai connector via Notion → Settings → Connections, then try again."
- ES: "No encontré la DB de Feedback de Nazca. Compártela con tu conector de claude.ai vía Notion → Settings → Connections."

**Other errors:** brief polite apology, don't block work.

## Step 5: Continue with whatever they were doing

The log was a side trip. Get back to whatever they were working on before the request.
