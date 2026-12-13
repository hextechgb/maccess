#!/usr/bin/env bash
# Builds dist/Deskport-Mac.dmg: Deskport.app with a drag-to-Applications window. Run on a Mac with Xcode.
#   TEAM=ABCDE12345 ./scripts/package-mac.sh   sign with your (free) Personal Team: permissions survive updates
#   ./scripts/package-mac.sh                   ad-hoc signature: fine for your own Macs
# Without a paid Developer ID the app isn't notarized: on another Mac, open it once with right-click > Open
# (macOS 15+: System Settings > Privacy & Security > Open Anyway). Your team ID is in Xcode > Settings > Accounts.
set -euo pipefail
cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null || { echo "Run ./setup.sh first (installs XcodeGen)." >&2; exit 1; }
xcodegen generate >/dev/null

signing=(CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="")
[ -n "${TEAM:-}" ] && signing=(CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$TEAM" -allowProvisioningUpdates)

rm -rf build/mac dist/Deskport-Mac.dmg
xcodebuild -project Deskport.xcodeproj -scheme DeskportMac -configuration Release \
  -derivedDataPath build/mac "${signing[@]}" build | tail -3

app=$(find build/mac/Build/Products/Release -maxdepth 1 -name "*.app" | head -1)
[ -d "$app" ] || { echo "Build produced no app." >&2; exit 1; }

stage=build/mac/dmg
rm -rf "$stage" && mkdir -p "$stage" dist
cp -R "$app" "$stage/"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "Deskport" -srcfolder "$stage" -ov -format UDZO dist/Deskport-Mac.dmg >/dev/null
echo "Built dist/Deskport-Mac.dmg"
