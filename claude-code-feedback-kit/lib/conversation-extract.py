#!/usr/bin/env python3
"""
conversation-extract.py — Extract conversation-only text from a Claude Code
transcript JSONL file.

Drops tool ceremony (tool_use, tool_result, thinking blocks). Keeps only:
  - user prompts (text content, excluding toolUseResult-bearing user events)
  - assistant text replies (text blocks only)

Output is a single string formatted as:
  USER: <prompt 1 text>

  ---

  ASSISTANT: <reply 1 text>

  ---

  USER: <prompt 2 text>
  ...

Usage:
  python3 conversation-extract.py <transcript.jsonl>          # to stdout
  python3 conversation-extract.py <transcript.jsonl> --json   # JSON {chars, text}

Empirically reduces typical transcripts to 3-10% of original size by stripping
tool I/O. Used by lib/feedback-capture.sh and bin/capture-stale-sessions.sh.
"""

import json
import sys
import argparse


def extract_conversation(jsonl_path: str) -> str:
    """Return the conversation-only text from a Claude Code transcript JSONL."""
    parts: list[str] = []

    with open(jsonl_path, "r", encoding="utf-8", errors="replace") as f:
        for raw_line in f:
            line = raw_line.strip()
            if not line:
                continue
            try:
                ev = json.loads(line)
            except Exception:
                continue

            typ = ev.get("type")
            msg = ev.get("message", {}) or {}

            # USER prompts — exclude tool-result-bearing user events
            if typ == "user" and ev.get("toolUseResult") is None:
                content = msg.get("content", "")
                text = _stringify_user_content(content)
                if text:
                    parts.append(f"USER: {text}")

            # ASSISTANT — keep text blocks only, drop tool_use, thinking
            elif typ == "assistant":
                content = msg.get("content", "")
                text = _stringify_assistant_content(content)
                if text:
                    parts.append(f"ASSISTANT: {text}")

            # All other events (tool_results, summaries, meta) are dropped.

    return "\n\n---\n\n".join(parts)


def _stringify_user_content(content) -> str:
    """User content is usually a plain string but can be an array."""
    if isinstance(content, str):
        return content.strip()
    if isinstance(content, list):
        out_parts = []
        for item in content:
            if isinstance(item, dict) and item.get("type") == "text":
                t = item.get("text", "")
                if t:
                    out_parts.append(t)
        return "\n".join(out_parts).strip()
    return ""


def _stringify_assistant_content(content) -> str:
    """Assistant content is always a list. Keep only `text` blocks."""
    if isinstance(content, str):
        return content.strip()
    if isinstance(content, list):
        out_parts = []
        for item in content:
            if isinstance(item, dict) and item.get("type") == "text":
                t = item.get("text", "")
                if t:
                    out_parts.append(t)
        return "\n".join(out_parts).strip()
    return ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("transcript", help="Path to .jsonl transcript file")
    ap.add_argument("--json", action="store_true",
                    help="Emit JSON {chars, text} instead of plain text")
    ap.add_argument("--max-chars", type=int, default=0,
                    help="If >0 and result exceeds, keep most-recent chars (tail). 0 = no cap.")
    args = ap.parse_args()

    text = extract_conversation(args.transcript)

    if args.max_chars > 0 and len(text) > args.max_chars:
        # Tail: keep most-recent N chars
        text = text[-args.max_chars:]

    if args.json:
        print(json.dumps({"chars": len(text), "text": text}))
    else:
        print(text)


if __name__ == "__main__":
    main()
