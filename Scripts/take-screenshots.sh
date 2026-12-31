#!/bin/bash
# Builds the app for the iPhone simulator, opens each screen on the sample
# project and saves a picture of it. Used by .github/workflows/ios.yml.
#   Scripts/take-screenshots.sh [folder] [part]
# Part 1 is the money half with the PDFs, part 2 the drawings; both by default.
set -euo pipefail
OUT=${1:-screenshots}
PART=${2:-all}
mkdir -p "$OUT"
SCHEME=$(xcodebuild -list -json -project JerryFieldPlans.xcodeproj | python3 -c 'import json,sys; s=json.load(sys.stdin)["project"]["schemes"]; print(next(x for x in s if "Core" not in x))')
xcodebuild build -project JerryFieldPlans.xcodeproj -scheme "$SCHEME" -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/sim \
  CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO > build-sim.log 2>&1 \
  || { grep -E "error:" build-sim.log | sort -u | head -60; exit 1; }
APP=$(find build/sim/Build/Products -maxdepth 2 -name '*.app' | head -1)
ID=$(defaults read "$PWD/$APP/Info.plist" CFBundleIdentifier)
# The newest large phone this machine has.
DEVICE=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
d=json.load(sys.stdin)["devices"]
c=[(k,x) for k,v in d.items() if "iOS" in k for x in v if "Pro Max" in x["name"]]
print(sorted(c,key=lambda t:(t[0],t[1]["name"]))[-1][1]["udid"])')
xcrun simctl boot "$DEVICE"; xcrun simctl bootstatus "$DEVICE" -b > /dev/null
xcrun simctl status_bar "$DEVICE" override --time 9:41 --batteryState charged --batteryLevel 100
shoot() { # name screen seconds [appearance]
  xcrun simctl terminate "$DEVICE" "$ID" 2>/dev/null || true
  xcrun simctl uninstall "$DEVICE" "$ID" 2>/dev/null || true
  xcrun simctl install "$DEVICE" "$APP"
  xcrun simctl ui "$DEVICE" appearance "${4:-light}"
  SIMCTL_CHILD_FP_SCREEN="$2" ${PRICED:+env SIMCTL_CHILD_FP_PRICED=1} xcrun simctl launch "$DEVICE" "$ID" > /dev/null \
    || echo "LAUNCH FAILED: $1" >> "$OUT/problems.txt"
  sleep "$3"
  xcrun simctl io "$DEVICE" screenshot --type=png "$OUT/$1.png" > /dev/null 2>&1
  sips -Z 1400 "$OUT/$1.png" > /dev/null
  # A crash leaves no process behind.
  local running; running=$(xcrun simctl spawn "$DEVICE" launchctl list || true)
  [[ "$running" == *"$ID"* ]] || echo "CRASHED: $1" >> "$OUT/problems.txt"
}
if [ "$PART" != 2 ]; then
  shoot projects projects 4
  shoot project project 5
  shoot estimate-start estimate 4
  export PRICED=1
  shoot project-priced project 9
  DATA=$(xcrun simctl get_app_container "$DEVICE" "$ID" data)
  cp "$DATA/Documents/"*.pdf "$OUT/" 2>/dev/null || echo "NO PDF" >> "$OUT/problems.txt"
  for s in estimate shopping proposal check report export versions takeoff scan prices settings backup; do
    shoot "$s" "$s" 9
  done
  shoot project-dark project 9 dark
fi
export PRICED=1
if [ "$PART" != 1 ]; then
  shoot lab lab 25
  cp "$(xcrun simctl get_app_container "$DEVICE" "$ID" data)/Documents/"lab-*.png "$OUT/" 2>/dev/null || true
  for s in plan editor 3d levels accuracy validation measurements walls room; do
    shoot "$s" "$s" 9
  done
  shoot 3d-dark 3d 10 dark
fi
cat "$OUT/problems.txt" 2>/dev/null || echo "No crashes."
find ~/Library/Logs/DiagnosticReports -name '*.ips' -exec cp {} "$OUT/" \; 2>/dev/null || true
