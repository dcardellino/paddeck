#!/bin/bash
# Runs the native iPad app's UI test in the simulator against a real agent on this Mac, and saves its screenshots.
#
#   scripts/ui-test.sh [screenshot-folder]
#
# The agent runs with a throwaway config (its own pairing keys and hook secret) and without media, so it doesn't
# touch ~/Library/Application Support/PadDeck or ask for Automation access. Set PADDECK_SIMULATOR to pick a device.
set -euo pipefail
cd "$(dirname "$0")/.."

DEVICE=${PADDECK_SIMULATOR:-"iPad Pro 13-inch (M5)"}
WORK=$(mktemp -d)
SHOTS=${1:-"$WORK/screenshots"}
mkdir -p "$SHOTS"
SHOTS=$(cd "$SHOTS" && pwd)
# Ports of its own, so a real agent running on the defaults (47823, 47824) doesn't get in the way.
PORT=${PADDECK_PORT:-47843}
HOOK_PORT=${PADDECK_HOOK_PORT:-47844}

SECRET=$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')
printf '{"port": %s, "hookPort": %s, "hookSecret": "%s", "permissionWaitSeconds": 90}\n' \
  "$PORT" "$HOOK_PORT" "$SECRET" > "$WORK/agent.json"

UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
name = sys.argv[1]
runtimes = json.load(sys.stdin)["devices"]
matches = [(runtime, device["udid"]) for runtime, devices in runtimes.items() for device in devices if device["name"] == name]
print(sorted(matches)[-1][1] if matches else "")' "$DEVICE")
[ -n "$UDID" ] || { echo "No simulator named “${DEVICE}”. Set PADDECK_SIMULATOR."; exit 1; }
xcrun simctl boot "$UDID" 2>/dev/null || true

echo "Building the app and its UI test…"
(cd Apps && xcodegen generate --quiet)
xcodebuild build-for-testing -project Apps/PadDeck.xcodeproj -scheme PadDeck -destination "id=$UDID" \
  -derivedDataPath "$WORK/build" > "$WORK/xcodebuild.log" 2>&1 || { tail -30 "$WORK/xcodebuild.log"; exit 1; }

# Start from a clean slate (the test declines the camera), grant what the calendar and weather widgets ask for so
# no alert covers the panel, and simulate a location.
xcrun simctl install "$UDID" "$WORK/build/Build/Products/Debug-iphonesimulator/PadDeck.app"
xcrun simctl privacy "$UDID" reset all local.paddeck.PadDeck
xcrun simctl privacy "$UDID" grant calendar local.paddeck.PadDeck
xcrun simctl privacy "$UDID" grant location local.paddeck.PadDeck
xcrun simctl location "$UDID" set 37.3349,-122.0090

echo "Building the agent…"
swift build --product paddeck-agent >/dev/null
# The simulator reaches the agent over loopback: macOS Local Network privacy may block the agent's replies on LAN
# addresses when it runs from a terminal that hasn't been allowed local network access.
.build/debug/paddeck-agent run --pair-app --no-web --no-media --no-codex --no-calendar --no-google --hosts 127.0.0.1 --config "$WORK/agent.json" \
  > "$WORK/agent.log" 2>&1 &
AGENT=$!
trap 'kill $AGENT 2>/dev/null || true; rm -f "$WORK/agent.json"' EXIT

LINK=""
for _ in $(seq 1 100); do
  LINK=$(grep -o 'paddeck://pair[^[:space:]]*' "$WORK/agent.log" | head -1 || true)
  [ -n "$LINK" ] && break
  sleep 0.1
done
[ -n "$LINK" ] || { echo "The agent didn't offer a pairing link:"; cat "$WORK/agent.log"; exit 1; }

echo "Running the UI test on ${DEVICE}…"
STATUS=0
TEST_RUNNER_PADDECK_PAIR_LINK="$LINK" \
TEST_RUNNER_PADDECK_HOOK_URL="http://127.0.0.1:$HOOK_PORT/hooks/claude" \
TEST_RUNNER_PADDECK_HOOK_SECRET="$SECRET" \
TEST_RUNNER_PADDECK_SCREENSHOTS="$SHOTS" \
  xcodebuild test-without-building -project Apps/PadDeck.xcodeproj -scheme PadDeck -destination "id=$UDID" \
    -derivedDataPath "$WORK/build" -resultBundlePath "$WORK/result.xcresult" \
    -only-testing:PadDeckUITests/PadDeckUITests \
    >> "$WORK/xcodebuild.log" 2>&1 || STATUS=$?

grep -E "Test Case|error:|failed|passed" "$WORK/xcodebuild.log" | grep -v "^\s*$" | tail -20 || true
echo
echo "Agent log:       $WORK/agent.log"
echo "xcodebuild log:  $WORK/xcodebuild.log"
echo "Screenshots:     $SHOTS"
exit $STATUS
