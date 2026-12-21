#!/bin/bash
# Runs the web panel's UI test in Mobile Safari on the simulator, against a real agent on this Mac, and saves its
# screenshots.
#
#   scripts/web-test.sh [screenshot-folder]
#
# The agent runs with a throwaway config (its own certificate authority, pairing keys and hook secret) on ports of
# its own, and without media, so it doesn't touch ~/Library/Application Support/PadDeck or ask for Automation access.
# Gmail and Google Calendar come from scripts/fake-google.py on 127.0.0.1, never from Google, and the agent leaves
# this Mac's calendars alone (--no-calendar): the terminal running the test may be allowed to read them.
# On the simulator, the script trusts the throwaway certificate authority (as installing the profile would), lets
# Safari use a simulated location for the weather widget, and leaves both in place. Set PADDECK_SIMULATOR to pick a
# device.
set -euo pipefail
cd "$(dirname "$0")/.."

DEVICE=${PADDECK_SIMULATOR:-"iPad Pro 13-inch (M5)"}
WORK=$(mktemp -d)
SHOTS=${1:-"$WORK/screenshots"}
mkdir -p "$SHOTS"
SHOTS=$(cd "$SHOTS" && pwd)
rm -f "$SHOTS/01-setup-untrusted.png"
PORT=${PADDECK_PORT:-47833}
HOOK_PORT=${PADDECK_HOOK_PORT:-47834}
WEB_PORT=${PADDECK_WEB_PORT:-47835}
SETUP_PORT=${PADDECK_SETUP_PORT:-47836}

SECRET=$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')
printf '{"port": %s, "hookPort": %s, "webPort": %s, "setupPort": %s, "hookSecret": "%s", "permissionWaitSeconds": 90}\n' \
  "$PORT" "$HOOK_PORT" "$WEB_PORT" "$SETUP_PORT" "$SECRET" > "$WORK/agent.json"

UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
name = sys.argv[1]
runtimes = json.load(sys.stdin)["devices"]
matches = [(runtime, device["udid"]) for runtime, devices in runtimes.items() for device in devices if device["name"] == name]
print(sorted(matches)[-1][1] if matches else "")' "$DEVICE")
[ -n "$UDID" ] || { echo "No simulator named “${DEVICE}”. Set PADDECK_SIMULATOR."; exit 1; }
xcrun simctl boot "$UDID" 2>/dev/null || true

echo "Building the UI tests…"
(cd Apps && xcodegen generate --quiet)
xcodebuild build-for-testing -project Apps/PadDeck.xcodeproj -scheme PadDeck -destination "id=$UDID" \
  -derivedDataPath "$WORK/build" > "$WORK/xcodebuild.log" 2>&1 || { tail -30 "$WORK/xcodebuild.log"; exit 1; }

# Apple Park, for the weather widget.
xcrun simctl privacy "$UDID" grant location com.apple.mobilesafari
xcrun simctl location "$UDID" set 37.3349,-122.0090

# A Codex session log with a usage report from 25 minutes ago, so the agent never reads the real ~/.codex.
mkdir -p "$WORK/codex/sessions/2026/12/19"
python3 -c '
import json, sys, time
now = time.time()
stamp = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(now - 25 * 60))
limits = {"limit_id": "codex", "plan_type": "plus",
          "primary": {"used_percent": 12.0, "window_minutes": 300, "resets_at": int(now + 3 * 3600)},
          "secondary": {"used_percent": 35.0, "window_minutes": 10080, "resets_at": int(now + 4 * 86400)}}
print(json.dumps({"timestamp": stamp, "type": "event_msg", "payload": {"type": "token_count", "rate_limits": limits}}))
' > "$WORK/codex/sessions/2026/12/19/rollout-ui-test.jsonl"

# Changed screens for the test to save next to agent.json while the panel is open, as the menu-bar app's editor
# does: "Today" renamed, and a new page with a button (a shell command, which the agent doesn't run here), Gmail, and
# a calendar showing two chosen Google calendars, one of them not ticked in Google Calendar.
python3 -c '
import json, sys
layout = json.load(open("Sources/PadDeckAgentCore/Web/Static/layout.json"))
for page in layout["pages"]:
    if page["name"] == "Today":
        page["name"] = "Later"
button = {"title": "Say Hi", "icon": "sparkles", "color": "teal", "action": {"shell": {"command": "true"}}}
calendars = ["google:team@group.calendar.google.com", "google:holidays@group.v.calendar.google.com"]
layout["pages"].append({"name": "Extra", "widgets": [
    {"kind": "button", "frame": [0, 0, 2, 2], "portrait": [0, 0, 2, 2], "button": button},
    {"kind": "mail", "frame": [2, 0, 5, 5], "portrait": [2, 0, 6, 4]},
    {"kind": "calendar", "frame": [7, 0, 5, 5], "portrait": [0, 4, 8, 4], "calendars": calendars}]})
json.dump(layout, open(sys.argv[1], "w"), indent=1)
' "$WORK/layout-edited.json"

AGENT=""
WATCHER=""
GOOGLE=""
trap 'kill $AGENT $WATCHER $GOOGLE 2>/dev/null || true; rm -f "$WORK/agent.json" "$WORK/google.json"' EXIT

# A stand-in for Google, and a google.json signed in to it, for the mail widget and Google's calendar events.
python3 -I scripts/fake-google.py "$WORK/google-port" 2> "$WORK/fake-google.log" &
GOOGLE=$!
for _ in $(seq 1 50); do [ -s "$WORK/google-port" ] && break; sleep 0.1; done
[ -s "$WORK/google-port" ] || { echo "The stand-in for Google didn't start:"; cat "$WORK/fake-google.log"; exit 1; }
GOOGLE_PORT=$(cat "$WORK/google-port")
cat > "$WORK/google.json" <<'JSON'
{"client": {"id": "1234-uitest.apps.googleusercontent.com"},
 "account": {"email": "jane@example.com", "refreshToken": "ui-test-refresh", "connected": "2026-12-20T09:00:00Z",
             "scopes": ["openid", "email", "https://www.googleapis.com/auth/gmail.metadata",
                        "https://www.googleapis.com/auth/calendar.calendarlist.readonly",
                        "https://www.googleapis.com/auth/calendar.events.readonly"]}}
JSON
chmod 600 "$WORK/google.json"

echo "Building the agent…"
swift build --product paddeck-agent >/dev/null
# The simulator reaches the agent over loopback: macOS Local Network privacy may block the agent's replies on LAN
# addresses when it runs from a terminal that hasn't been allowed local network access.
.build/debug/paddeck-agent run --pair --no-media --hosts 127.0.0.1 --config "$WORK/agent.json" \
  --web-root Sources/PadDeckAgentCore/Web/Static --codex-home "$WORK/codex" --no-calendar \
  --google-api "http://127.0.0.1:$GOOGLE_PORT/" > "$WORK/agent.log" 2>&1 &
AGENT=$!

SETUP=""
for _ in $(seq 1 100); do
  SETUP=$(grep -o "http://127.0.0.1:$SETUP_PORT/#[A-Z0-9]*" "$WORK/agent.log" | head -1 || true)
  [ -n "$SETUP" ] && break
  sleep 0.1
done
[ -n "$SETUP" ] || { echo "The agent didn't offer a setup link:"; cat "$WORK/agent.log"; exit 1; }
.build/debug/paddeck-agent certificate --config "$WORK/agent.json" > "$WORK/ca.pem" 2>/dev/null

# When the test has photographed the setup page asking for trust, trust the agent's certificate authority, as
# installing the profile and turning on trust in Settings would.
(
  for _ in $(seq 1 900); do
    if [ -f "$SHOTS/01-setup-untrusted.png" ]; then
      xcrun simctl keychain "$UDID" add-root-cert "$WORK/ca.pem" && echo "Trusted the agent's certificate in the simulator."
      exit 0
    fi
    sleep 0.2
  done
) &
WATCHER=$!

echo "Running the web panel's UI test on ${DEVICE}…"
STATUS=0
TEST_RUNNER_PADDECK_SETUP_URL="$SETUP" \
TEST_RUNNER_PADDECK_HOOK_URL="http://127.0.0.1:$HOOK_PORT/hooks/claude" \
TEST_RUNNER_PADDECK_HOOK_SECRET="$SECRET" \
TEST_RUNNER_PADDECK_SCREENSHOTS="$SHOTS" \
TEST_RUNNER_PADDECK_LAYOUT_FILE="$WORK/layout.json" \
TEST_RUNNER_PADDECK_EDITED_LAYOUT="$WORK/layout-edited.json" \
TEST_RUNNER_PADDECK_GOOGLE=1 \
  xcodebuild test-without-building -project Apps/PadDeck.xcodeproj -scheme PadDeck -destination "id=$UDID" \
    -derivedDataPath "$WORK/build" -resultBundlePath "$WORK/result.xcresult" \
    -only-testing:PadDeckUITests/WebPanelUITests \
    >> "$WORK/xcodebuild.log" 2>&1 || STATUS=$?

grep -E "Test Case|error:|failed|passed" "$WORK/xcodebuild.log" | grep -v "^\s*$" | tail -20 || true
echo
echo "Agent log:       $WORK/agent.log"
echo "Google stand-in: $WORK/fake-google.log"
echo "xcodebuild log:  $WORK/xcodebuild.log"
echo "Screenshots:     $SHOTS"
exit $STATUS
