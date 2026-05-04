# Claude Code Feedback DB — Schema

Database name: **Claude Code Feedback**
Workspace: Nazca (lives in whichever Notion workspace the integration token is scoped to)

| Property name | Type | Options / notes |
|---|---|---|
| Entry | Title | (default) |
| Source | Select | `auto-stop-hook`, `periodic-checkpoint`, `voluntary-feedback`, `proactive-skill-prompt` |
| User | Rich text | macOS `$USER` for hooks, user-stated for skill/slash |
| Sentiment | Select | `positive`, `friction`, `blocker`, `neutral` |
| What I tried | Rich text | Free text |
| What worked / didn't | Rich text | Free text — may be English or Spanish |
| Friction or suggestion | Rich text | Free text — improvement ideas, confusion points |
| Recent user messages | Rich text | Last 10 user messages, joined with `\n---\n`. Truncated to 1900 chars to stay under Notion's 2000-char limit. |
| Tools or commands | Multi-select | Free-form add as needed (e.g., `bash`, `read`, `write`, `/feedback`, model name) |
| Session minutes | Number | Hook-computed |
| Turn count | Number | User prompts in session at capture time |
| Working directory | Rich text | `$PWD` at capture |
| Language detected | Select | `en`, `es`, `mixed`, `unknown` |
| Session ID | Rich text | Lets analysis group hook entries by session |
| Reviewed | Checkbox | For the team triaging |
| Timestamp | Date | ISO datetime, with time component |

## Why these fields

- **Source** is the primary discriminator. Filter views by it: "show only proactive captures", "show only checkpoints from sessions over 30 turns", etc.
- **Recent user messages** is the highest-value qualitative field — actual prompts users wrote to Claude. Sort by length, scan for confusion patterns, group by working directory to see workflow types.
- **Session ID** lets you reconstruct a single session: query for one session_id and you get all its checkpoints + the final stop entry, in timestamp order.
- **Sentiment** is the manual/model-classified field that lets the team prioritize. Hook entries leave it blank (no opinion); skill/slash entries fill it from user.
- **Reviewed** is the team's working state — toggle as you process entries.
