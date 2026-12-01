#!/bin/bash
# Build PocketOBD and run it natively on this Apple-silicon Mac ("Designed for iPhone").
# Same as choosing "My Mac (Designed for iPhone)" in Xcode and pressing Run.
#   ./run-on-mac.sh          normal (scans for the dongle over Bluetooth)
#   ./run-on-mac.sh -demo    start in demo mode with a simulated car
set -euo pipefail
cd "$(dirname "$0")"

MAC_ID=$(xcodebuild -project PocketOBD.xcodeproj -scheme PocketOBD -showdestinations 2>/dev/null |
  grep "variant:Designed for" | sed -E 's/.*id:([^,]+),.*/\1/' | head -1)
[ -n "$MAC_ID" ] || { echo "This Mac can't run iPhone apps (needs Apple silicon)."; exit 1; }

xcodebuild -project PocketOBD.xcodeproj -scheme PocketOBD -destination "id=$MAC_ID" \
  -derivedDataPath build -allowProvisioningUpdates -quiet build

# macOS runs iPhone apps from a wrapper bundle (the same layout App Store iPhone apps use).
APP=build/MacApp/PocketOBD.app
rm -rf "$APP" && mkdir -p "$APP/Wrapper"
cp -R build/Build/Products/Debug-iphoneos/PocketOBD.app "$APP/Wrapper/"
ln -s Wrapper/PocketOBD.app "$APP/WrappedBundle"

pkill -f "Wrapper/PocketOBD.app/PocketOBD" 2>/dev/null || true
open "$APP" --args "$@"
echo "PocketOBD is running on this Mac."
