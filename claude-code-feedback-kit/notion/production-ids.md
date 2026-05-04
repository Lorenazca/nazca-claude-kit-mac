# Production IDs — Nazca Workspace

**Database:** Claude Code Feedback (in nazcavc Notion workspace)
**Created:** 2026-05-04 via Notion API using the team integration token

| Resource | ID |
|---|---|
| Parent page (admin-created) | `356b744c-0360-805f-ba0f-cf44eaea6271` |
| Database | `5670b242-1386-4f71-8d52-ccdf3ff6f30b` |
| **data_source_id** (used by kit) | **`e3213e6f-954a-4211-9837-8e1fffe01786`** |

## What's wired

- `commands/team-feedback.md` and `skills/capturing-feedback/SKILL.md` reference the data_source_id above
- For the optional hook path, `~/.claude/secrets/nazca-feedback.env` holds:
  ```
  export NAZCA_NOTION_TOKEN="ntn_..." # team integration secret
  export NAZCA_FEEDBACK_DB_ID="e3213e6f-954a-4211-9837-8e1fffe01786"
  ```

## To re-target a different DB later

```bash
./bin/swap-ds-id.sh <new-data-source-id>
```
Updates both files. Re-tarball and reship.

## Schema note

Created with same schema as `notion/feedback-db-schema.md` minus the dropped
"Tools or commands" multi-select (auto-create limitation, see memory file).
