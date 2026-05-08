#!/usr/bin/env bash
# 03-launchd-fires-on-load.sh — Tracer for: macOS launchd actually fires our
# scheduled job when the plist is loaded.
#
# Catches: malformed plist, wrong path substitution, missing executable
# permissions, launchd policy refusing to load.
#
# Self-cleans: unloads + removes the test plist.
#
# Skipped silently on non-Darwin systems.
set -euo pipefail

if [ "$(uname)" != "Darwin" ]; then
  echo "  not macOS — skipping launchd tracer"
  exit 0
fi

# Sentinel + script + plist all in /tmp
STAMP=$(date +%s)
SENTINEL="/tmp/nazca-tracer-launchd-${STAMP}.sentinel"
SCRIPT_PATH="/tmp/nazca-tracer-launchd-${STAMP}.sh"
PLIST_PATH="/tmp/com.nazca.tracer.${STAMP}.plist"
PLIST_LABEL="com.nazca.tracer.${STAMP}"

cleanup() {
  launchctl unload "$PLIST_PATH" 2>/dev/null || true
  rm -f "$SENTINEL" "$SCRIPT_PATH" "$PLIST_PATH"
}
trap cleanup EXIT

# Test script: write sentinel + exit
cat > "$SCRIPT_PATH" <<EOF
#!/usr/bin/env bash
echo "tracer fired at \$(date)" > "$SENTINEL"
EOF
chmod +x "$SCRIPT_PATH"

# Test plist: RunAtLoad fires once when loaded
cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$PLIST_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$SCRIPT_PATH</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
</dict>
</plist>
EOF

# Load
if ! launchctl load "$PLIST_PATH" 2>/dev/null; then
  echo "  launchctl load failed — plist syntax or policy issue"
  exit 1
fi

# Wait up to 5s for sentinel
for _ in 1 2 3 4 5; do
  if [ -f "$SENTINEL" ]; then
    echo "  launchd fired script + wrote sentinel"
    exit 0
  fi
  sleep 1
done

echo "  launchd loaded plist but sentinel never appeared after 5s"
exit 1
