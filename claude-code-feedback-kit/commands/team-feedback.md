# /team-feedback

Capture voluntary feedback about Claude Code to the team Notion database via the user's own claude.ai Notion MCP connector. No tokens, no secrets.

⚠️ NOT to be confused with `/feedback` (Claude Code's built-in bug-report command).

## Architecture

This command writes to the team Feedback DB via `mcp__claude_ai_Notion__notion-create-pages`. The user just needs:
- Their claude.ai Notion connector active (one-time OAuth via `/mcp`)
- The Feedback DB shared with their Notion workspace

**Feedback DB data_source_id:** `e3213e6f-954a-4211-9837-8e1fffe01786` (staging on personal — replace with Nazca DS ID after migration).

## Step 1: Detect the user's language

Look at the user's recent messages. Set `lang` = `en` | `es` | `mixed` | `unknown`. **Ask all questions in their language.** Field names in Notion stay English; their answers stay in whatever they wrote.

## Step 2: Ask 3 quick questions

Just ask in a regular message — no AskUserQuestion needed for free-text answers.

1. **What were you trying to do?** / **¿Qué estabas intentando hacer?**
2. **What worked or didn't work?** / **¿Qué funcionó o qué no funcionó?**
3. **Anything else — a suggestion, friction, or win?** / **¿Algo más — una sugerencia, fricción, o un acierto?**

Then ask sentiment:
- **Pick one:** `positive` | `friction` | `blocker` | `neutral`
- **Elige uno:** `positive` | `friction` | `blocker` | `neutral`

If the user just typed `/team-feedback` without context, ask the first question. If they typed `/team-feedback <text>` with arguments, treat the text as their initial answer to "what were you trying to do?" and follow up from there.

## Step 3: Gather metadata

```bash
echo "USER=${USER:-unknown}"
echo "PWD=${PWD:-unknown}"
date -u +"%Y-%m-%dT%H:%M:%S.000Z"
```

## Step 4: Show what you'll post and confirm

Display the captured fields back to the user in their language. Let them edit before posting.

## Step 5: POST via MCP

Call `mcp__claude_ai_Notion__notion-create-pages` with these args:

```
parent: {"data_source_id": "e3213e6f-954a-4211-9837-8e1fffe01786"}
pages: [{
  "properties": {
    "Entry":                  "Feedback: <user> @ <HH:MM>",
    "Source":                 "voluntary-feedback",
    "User":                   "<user>",
    "Working directory":      "<pwd>",
    "What I tried":           "<answer 1>",
    "What worked or didn't":  "<answer 2>",
    "Friction or suggestion": "<answer 3>",
    "Sentiment":              "<sentiment>",
    "Language detected":      "<lang>",
    "date:Timestamp:start":     "<ISO datetime from step 3>",
    "date:Timestamp:is_datetime": 1
  }
}]
```

## Step 6: Confirm or handle errors

If the POST returns a page object with an `id`:
- EN: "Captured. Thanks for the feedback!"
- ES: "Capturado. ¡Gracias por el feedback!"

### If it errors — handle politely

**Connector not configured** (OAuth/auth error, "not connected", or `mcp__claude_ai_Notion__*` not available):
- EN: "Your Claude.ai Notion connector isn't set up yet. Run `/mcp`, connect Notion, then try `/team-feedback` again. (One-time setup.)"
- ES: "Tu conector de Notion en Claude.ai no está configurado todavía. Corre `/mcp`, conecta Notion, y después corre `/team-feedback` otra vez. (Configuración de una vez.)"

**404 / page not found / data source not found** (DB not shared with this user's workspace):
- EN: "I couldn't find the team Feedback DB in your Notion. Ask your team admin to share the '[MIGRATE TO NAZCA] Claude Code Feedback' database with your workspace, then try again."
- ES: "No encontré la base de datos de Feedback del equipo en tu Notion. Pídele a tu admin que comparta la base '[MIGRATE TO NAZCA] Claude Code Feedback' con tu workspace, después intenta de nuevo."

**Other errors:**
- EN: "Couldn't save your feedback right now — technical issue. I noted what you said and we can try again later."
- ES: "No pude guardar tu feedback ahora mismo — problema técnico. Anoté lo que dijiste y podemos intentar más tarde."

In all error cases: do not block the user. Brief apology, then continue.

$ARGUMENTS
