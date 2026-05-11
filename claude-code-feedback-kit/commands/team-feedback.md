# /team-feedback

Capture voluntary feedback about Claude Code to the team Notion database.

⚠️ NOT to be confused with `/feedback` (Claude Code's built-in bug-report command).

## Architecture (v2.2)

This command writes to the team Feedback DB via Notion MCP. Two MCP paths are supported — pick whichever is available in this session:

- **`mcp__notion-nazca__API-post-page`** — token-backed MCP server, scoped to the Nazca workspace. Registered automatically by `install.sh --with-hooks`. Use this if available.
- **`mcp__claude_ai_Notion__notion-create-pages`** — claude.ai Notion connector. Use this if `notion-nazca` isn't registered AND your claude.ai is connected to the Nazca workspace.

Run `/mcp` to see which servers are connected. The connector tool name varies by environment — on Claude Cowork / Factory the prefix may look like `mcp__88909cc3-*__notion-create-pages`. Use whichever Notion-creating tool `/mcp` shows; payload shape is identical. If neither path reaches the Feedback DB, see error guidance below.

**Feedback DB data_source_id:** `e3213e6f-954a-4211-9837-8e1fffe01786` (Nazca workspace).

**v2.2 capture model:** rows arrive with `Summary status: pending`. Admin runs `/summarize-pending` later to generate analysis. This command does NOT call any model to summarize.

## Adherence guards (READ THIS, MODEL)

- **STOP after Step 6.** Don't invent extra steps or fields.
- **Use ONLY exact property names** in Step 6's payload.
- **Use ONLY allowlisted values:**
  - `Source` must be `"voluntary-feedback"`.
  - `Sentiment` must be one of: `positive`, `friction`, `blocker`, `neutral`.
  - `Language detected` must be one of: `en`, `es`, `mixed`, `unknown`.
  - `Summary status` must be `"pending"`.
- Do NOT populate `Summary`, `Friction type`, `Workflow opportunities`, or `Conversation` — admin script fills the first three; the Conversation field is for hook captures only.

## Step 1: Detect language

Look at the user's recent messages. Set `lang` = `en` | `es` | `mixed` | `unknown`. **Ask all questions in their language.**

## Step 2: Ask 3 quick questions

1. **What were you trying to do?** / **¿Qué estabas intentando hacer?**
2. **What worked or didn't work?** / **¿Qué funcionó o qué no funcionó?**
3. **Anything else — a suggestion, friction, or win?** / **¿Algo más — una sugerencia, fricción, o un acierto?**

Then sentiment:
- **Pick one:** `positive` | `friction` | `blocker` | `neutral`

If the user typed `/team-feedback <text>`, treat the text as their initial answer to question 1.

## Step 3: Concatenate answers into User feedback

Single string with labels in user's language:

English:
```
What I tried: <answer 1>
What worked or didn't: <answer 2>
Other: <answer 3>
```

Spanish:
```
Qué intenté: <answer 1>
Qué funcionó o no: <answer 2>
Otro: <answer 3>
```

## Step 4: Gather metadata

```bash
echo "USER=${NAZCA_FEEDBACK_USER:-${USER:-unknown}}"
echo "PWD=${PWD:-unknown}"
date -u +"%Y-%m-%dT%H:%M:%S.000Z"
```

(`NAZCA_FEEDBACK_USER` is preferred when set in `~/.claude/secrets/nazca-feedback.env` — falls back to OS `$USER`.)

## Step 5: Show what you'll post and confirm

Display the captured fields back to the user in their language. Let them edit before posting.

## Step 6: POST via MCP

**If `mcp__notion-nazca__*` tools are available**, call `mcp__notion-nazca__API-post-page` with:

```
parent: { "data_source_id": "e3213e6f-954a-4211-9837-8e1fffe01786" }
properties: {
  "Entry":              { "title":     [{ "type": "text", "text": { "content": "Feedback: <user> @ <HH:MM>" } }] },
  "Source":             { "select":    { "name": "voluntary-feedback" } },
  "Summary status":     { "select":    { "name": "pending" } },
  "User":               { "rich_text": [{ "type": "text", "text": { "content": "<user>" } }] },
  "Working directory":  { "rich_text": [{ "type": "text", "text": { "content": "<pwd>" } }] },
  "User feedback":      { "rich_text": [{ "type": "text", "text": { "content": "<concatenated from Step 3>" } }] },
  "Sentiment":          { "select":    { "name": "<positive|friction|blocker|neutral>" } },
  "Conversation chars": { "number":    0 },
  "Language detected":  { "select":    { "name": "<en|es|mixed|unknown>" } },
  "Created at":         { "date":      { "start": "<ISO datetime from Step 4>" } }
}
```

**ELSE if `mcp__claude_ai_Notion__notion-create-pages` is available** (claude.ai connector path), call it with the same data shape but using the connector's flatter schema (string values for select/rich_text fields):

```
parent: {"data_source_id": "e3213e6f-954a-4211-9837-8e1fffe01786"}
pages: [{
  "properties": {
    "Entry":              "Feedback: <user> @ <HH:MM>",
    "Source":             "voluntary-feedback",
    "Summary status":     "pending",
    "User":               "<user>",
    "Working directory":  "<pwd>",
    "User feedback":      "<concatenated from Step 3>",
    "Sentiment":          "<sentiment>",
    "Conversation chars": 0,
    "Language detected":  "<lang>",
    "date:Created at:start":     "<ISO from Step 4>",
    "date:Created at:is_datetime": 1
  }
}]
```

**STOP HERE.**

## Confirm or handle errors

If the POST returns a page object with an `id`:
- EN: "Captured. Thanks for the feedback!"
- ES: "Capturado. ¡Gracias por el feedback!"

### Errors

**Neither MCP server available** (`mcp__notion-nazca__*` AND `mcp__claude_ai_Notion__*` both unavailable):
- EN: "No Notion MCP server is connected. If your claude.ai is part of the Nazca workspace, run `/mcp` and connect Notion. Otherwise ask your admin to register the `notion-nazca` MCP server (token-backed)."
- ES: "Ningún servidor MCP de Notion está conectado. Si tu claude.ai pertenece al workspace de Nazca, corre `/mcp` y conecta Notion. Si no, pídele a tu admin que registre el servidor MCP `notion-nazca` (con token)."

**404 / page not found / data source not found:**
- EN: "Couldn't find the Nazca Feedback DB. Either share it with your claude.ai connector via Notion → Settings → Connections, or have admin grant the integration token access."
- ES: "No encontré la DB de Feedback de Nazca. O compártela con tu conector de claude.ai vía Notion → Settings → Connections, o pídele a tu admin que dé acceso al token de la integración."

**Validation 400** (unknown property/value):
- EN: "Notion rejected a field — kit/schema mismatch. Tell admin to re-run `bin/setup-notion-db.sh`."
- ES: "Notion rechazó un campo — desajuste de esquema. Avísale al admin que corra `bin/setup-notion-db.sh`."

**Other errors:** brief polite message, don't block work.

$ARGUMENTS
