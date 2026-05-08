#!/usr/bin/env bash
# 00-run-all.sh — Run every tracer in this directory in order. Exit non-zero
# on any failure so install.sh can abort cleanly.
#
# Each tracer hits REAL infrastructure (live Notion DB, real launchd, real
# hook scripts). Tracers self-clean — any row they POST gets archived; any
# launchd job they install gets unloaded.
#
# Usage:
#   bash tests/tracers/00-run-all.sh             # run all
#   bash tests/tracers/00-run-all.sh --skip-write # skip tracers that write to live DB
#   bash tests/tracers/00-run-all.sh --only=01,04 # run only specific tracers

set +e
TRACERS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SKIP_WRITE=false
ONLY_SET=""
for arg in "$@"; do
  case "$arg" in
    --skip-write) SKIP_WRITE=true ;;
    --only=*) ONLY_SET="${arg#--only=}" ;;
    -h|--help)
      echo "Usage: $0 [--skip-write] [--only=01,02,...]"
      exit 0 ;;
  esac
done

PASS=0
FAIL=0
SKIP=0
FAILED_NAMES=()

run_tracer() {
  local script="$1"
  local name; name=$(basename "$script" .sh)
  local num; num="${name%%-*}"

  if [ -n "$ONLY_SET" ] && ! echo ",$ONLY_SET," | grep -q ",$num,"; then
    SKIP=$((SKIP+1))
    return 0
  fi

  if $SKIP_WRITE && grep -q "WRITES_TO_LIVE_DB=1" "$script" 2>/dev/null; then
    printf "  ⊘ %s — skipped (--skip-write)\n" "$name"
    SKIP=$((SKIP+1))
    return 0
  fi

  printf "  ▸ %s ... " "$name"
  local out exit_code
  out=$(bash "$script" 2>&1)
  exit_code=$?
  if [ "$exit_code" -eq 0 ]; then
    PASS=$((PASS+1))
    echo "PASS"
  else
    FAIL=$((FAIL+1))
    FAILED_NAMES+=("$name")
    echo "FAIL"
    # Print last 15 lines of output for debugging
    echo "$out" | tail -15 | sed 's/^/      /'
  fi
}

echo "Nazca Feedback Kit — Tracer Suite"
echo "==================================="
echo ""
echo "Each tracer validates ONE integration surface against real infrastructure."
echo "Failure here means an integration assumption is wrong — fix BEFORE proceeding."
echo ""

for script in "$TRACERS_DIR"/[0-9][0-9]-*.sh; do
  [ -f "$script" ] || continue
  [ "$(basename "$script")" = "00-run-all.sh" ] && continue
  run_tracer "$script"
done

echo ""
echo "==================================="
echo "Tracers: $PASS passed, $FAIL failed, $SKIP skipped"
if [ "$FAIL" -gt 0 ]; then
  echo ""
  echo "FAILED tracers (integration surfaces broken):"
  for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done
  echo ""
  echo "Fix these before continuing. The integration surface they probe is wrong."
fi
exit "$FAIL"
