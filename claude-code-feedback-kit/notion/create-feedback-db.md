# Creating the Feedback DB in Nazca Notion

Once the `notion-nazca` MCP server is registered (see top-level README), use this prompt to create the DB:

> "Create a new Notion database in the Nazca workspace called 'Claude Code Feedback' using the schema in `feedback-db-schema.md`. Use `mcp__notion-nazca__notion-create-database`. After creation, return the `data_source_id`."

Then:
1. Save the returned `data_source_id` — this is `NAZCA_FEEDBACK_DB_ID` for `secrets.env`.
2. Add an entry to `~/.claude/CLAUDE.md` under "Database IDs — Nazca Workspace":
   ```
   | Database | data_source_id |
   |----------|----------------|
   | Claude Code Feedback | <id> |
   ```
3. Share the DB with the team. Add views:
   - **All Recent** — sort by Timestamp desc
   - **Friction & Blockers** — filter Sentiment in (`friction`, `blocker`)
   - **Voluntary only** — filter Source = `voluntary-feedback`
   - **Unreviewed** — filter Reviewed = unchecked
