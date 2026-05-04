# Claude Code Feedback Kit

A small bundle of skills and hooks that lets the team capture feedback about Claude Code to a shared Notion database. Installs into your `~/.claude/` directory.

Un pequeño paquete de skills y hooks que permite al equipo capturar feedback sobre Claude Code en una base de datos compartida de Notion. Se instala en tu carpeta `~/.claude/`.

---

## What it does / Qué hace

Four ways to capture feedback, all writing to the same Notion database:

Cuatro formas de capturar feedback, todas escribiendo a la misma base de datos de Notion:

| Mechanism | When | English | Español |
|---|---|---|---|
| **`/team-feedback`** | You type it | Quick voluntary feedback (3 questions) | Feedback voluntario rápido (3 preguntas) |
| **Proactive skill** | Claude notices friction | Claude offers to capture | Claude ofrece capturar |
| **Stop hook** *(optional)* | At session end | Auto-posts session summary | Publica resumen automáticamente |
| **Checkpoint hook** *(optional)* | Every 10 prompts | Auto-snapshot mid-session | Snapshot automático a mitad de sesión |

The two **slash + skill** mechanisms run via your own `claude.ai` Notion connector — no tokens, no secrets. Just install and use.

The two **hook** mechanisms are optional power-user features. They run as shell scripts outside Claude Code and need a Notion integration token to POST.

---

## What gets captured / Qué se captura

**Captured / Se captura:**
- Your prompts to Claude (voluntary feedback you give, plus the last 10 prompts when hooks are enabled) / Tus prompts a Claude
- Session metadata: when, how long, how many prompts / Metadata: cuándo, duración, número de prompts
- Your working directory / Tu directorio de trabajo
- Sentiment + language (en/es) when you give voluntary or proactive feedback / Sentimiento + idioma

**NOT captured / NO se captura:**
- File contents / Contenido de archivos
- Claude's responses to you / Las respuestas de Claude
- Anything outside Claude Code / Nada fuera de Claude Code

The team leadership reviews this data to understand how you use Claude Code and improve the tools. / El equipo de liderazgo revisa estos datos para entender cómo usas Claude Code y mejorar las herramientas.

---

## Install / Instalación

**Prerequisites / Requisitos:**
- macOS or Linux with Claude Code installed
- Your `claude.ai` Notion connector active (run `/mcp` inside Claude Code → connect Notion if you haven't yet)
- The team Feedback DB shared with your Notion workspace (the admin handles this)

**Default install — slash + skill only, no token needed:**

```bash
cd /path/to/claude-code-feedback-kit
./install.sh
```

This copies `commands/team-feedback.md` and `skills/capturing-feedback/` into `~/.claude/`. That's it. No prompts, no secrets.

**Full install — also enables auto Stop + every-10-turns hooks:**

```bash
./install.sh --with-hooks
```

This adds the hook scripts and prompts you for a Notion integration token (`ntn_…`). Hooks can't use MCP because they run outside Claude Code. To get a token: Notion → Settings → Connections → Develop or manage integrations → New internal integration. Then share the Feedback DB with that integration.

**After install:** restart Claude Code so it picks up the new slash command + skill.

---

## How to give feedback / Cómo dar feedback

**Anytime / En cualquier momento:** type `/team-feedback` in Claude Code. Answer 3 quick questions in English or Spanish.

> ⚠️ Note: `/feedback` (without `team-`) is Claude Code's built-in bug-report command — it does NOT post to our team DB. Always use `/team-feedback`.
>
> ⚠️ Nota: `/feedback` (sin `team-`) es el comando de bug-report integrado de Claude Code — NO publica en nuestra base. Usa siempre `/team-feedback`.

**Just keep working / Solo sigue trabajando:** Claude offers to capture feedback when it notices you're stuck or when something works really well — in the language you're using. If you installed `--with-hooks`, auto-snapshots happen at session end and every 10 prompts with no action needed.

---

## Where the data goes / Dónde van los datos

The Notion database called **Claude Code Feedback** in the team workspace. Ask the admin for the link.

---

## Opt out / Desactivar

**Disable just the auto hooks (keep `/team-feedback`):** edit `~/.claude/settings.json` and remove the entries under `.hooks.Stop` and `.hooks.UserPromptSubmit` that point to `feedback-stop.sh` / `feedback-checkpoint.sh`.

**Remove everything:**
```bash
rm -rf ~/.claude/skills/capturing-feedback
rm ~/.claude/commands/team-feedback.md
rm -f ~/.claude/hooks/feedback-stop.sh ~/.claude/hooks/feedback-checkpoint.sh
rm -f ~/.claude/secrets/nazca-feedback.env
# Then manually remove the hook entries from ~/.claude/settings.json if you installed --with-hooks
```

---

## Troubleshooting / Solución de problemas

**`/team-feedback` says "Unknown command":**
- Restart Claude Code (slash commands load at session start)
- Verify the file exists: `ls ~/.claude/commands/team-feedback.md`

**`/team-feedback` runs but says "Notion connector not configured":**
- Run `/mcp` inside Claude Code → connect Notion (one-time OAuth)

**`/team-feedback` runs but says "couldn't find the Feedback DB":**
- The team admin needs to share the Feedback DB with your Notion workspace
- Confirm with the admin that you have access

**Proactive skill never offers feedback:**
- The model decides when to invoke based on context. If you're not showing friction signals, it won't offer. Type `/team-feedback` manually anytime.
- El modelo decide cuándo invocarlo según el contexto. Si no muestras señales de fricción, no ofrece. Escribe `/team-feedback` manualmente cuando quieras.

**Hooks aren't firing (only relevant if you installed `--with-hooks`):**
- Check the log: `tail -f ~/.claude/logs/feedback-hook.log`
- Verify secrets: `cat ~/.claude/secrets/nazca-feedback.env`
- Verify settings: `jq .hooks ~/.claude/settings.json`
- Restart Claude Code so the harness re-reads settings.json
