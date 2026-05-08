#!/usr/bin/env bash
# feedback-session-end.sh — SessionEnd hook wrapper, mode=session-end.
# Fires once per actual session termination (deduplicated by sid).
#
# All logic in lib/feedback-capture.sh.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$SCRIPT_DIR/../lib/feedback-capture.sh" --mode=session-end
