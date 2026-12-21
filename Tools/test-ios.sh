#!/bin/bash
# Run with bash Tools/test-ios.sh on a Mac with Xcode and an installed iPhone simulator.
# Override automatic selection with SIMULATOR_UDID. Simulator signing needs no Apple account.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -version
plutil -lint Config/Info.plist Luno.xcodeproj/project.pbxproj
if [[ -z "${SIMULATOR_UDID:-}" ]]; then
  SIMULATOR_UDID="$(xcrun simctl list devices available --json | /usr/bin/python3 -c '
import sys, json, re
rows = []
for key, devices in json.load(sys.stdin)["devices"].items():
    version = re.search(r"\.iOS-(\d+)-(\d+)", key)
    if not version or int(version[1]) < 18:
        continue
    for d in devices:
        if d["name"].startswith("iPhone") and d.get("isAvailable"):
            rows.append((d["name"] == "iPhone 17", int(version[1]), int(version[2]), d["udid"]))
if not rows:
    sys.exit("Install an iPhone simulator with iOS 18+ in Xcode Settings > Components.")
print(max(rows)[-1])
')"
fi
echo "iPhone Simulator $(xcrun simctl list devices available | grep -F "($SIMULATOR_UDID)")"
args=(-project Luno.xcodeproj -scheme Luno -configuration Debug -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" -derivedDataPath "$PWD/.build/DerivedData")
failed=0
if [[ "${LUNO_ONLINE_CHECKS:-0}" == 1 ]]; then
  xcodebuild "${args[@]}" -parallel-testing-enabled NO 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG LUNO_ONLINE_CHECKS' test || failed=$?
  # Xcode shuts down the device when testing ends. Only collect this run's named views.
  mkdir -p .build/Screens
  xcrun simctl bootstatus "$SIMULATOR_UDID" -b
  container=$(xcrun simctl get_app_container "$SIMULATOR_UDID" com.example.luno.iphone17 data)
  for view in home menu discover search recording library light player lyrics queue settings melly gym song tile song-later story lossless album sites bandcamp translit shelves catalog radio storage playback import free free-search artist release sources server onair folders folders-empty; do
    cp "$container/Documents/luno-$view.png" .build/Screens/ || failed=1
  done
  # Sound with another app in front. A simulator cannot lock its screen, so that stays for the iPhone.
  log="$container/Documents/luno-background.txt"
  rm -f "$log"
  SIMCTL_CHILD_LUNO_BACKGROUND_CHECK=1 xcrun simctl launch "$SIMULATOR_UDID" com.example.luno.iphone17 >/dev/null || true
  for _ in $(seq 30); do grep -q 'playing true' "$log" 2>/dev/null && break; sleep 1; done
  sleep 3
  xcrun simctl launch "$SIMULATOR_UDID" com.apple.Preferences >/dev/null || true
  for _ in $(seq 70); do grep -qE '^(done|failed|no songs)' "$log" 2>/dev/null && break; sleep 1; done
  sed 's/^/LUNO_CHECK background /' "$log" || true
  # The views are kept even when a test fails.
  if [[ $failed != 0 ]]; then exit "$failed"; fi
else
  xcodebuild "${args[@]}" -parallel-testing-enabled NO test
fi
# Compile the opt-in code too. Catalog authorization is only checked on-device.
xcodebuild "${args[@]}" 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) MUSIC_KIT' build
