#!/bin/bash
# The download: a Developer ID, notarized app in a disk image, build/ztOS-Mirror.dmg.
#
#   ENV=/path/to/.env scripts/release.sh
#
# Needs: Xcode signed in to the team (its cloud-managed Developer ID
# certificate signs the export), xcodegen, uv, and a .env with FASTLANE_TEAM_ID,
# FASTLANE_USER and FASTLANE_APPLE_APPLICATION_SPECIFIC_PASSWORD for notarytool
# (default: .env beside this repo's README, not committed).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)   # off the external volume: Xcode's tools trip on it
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
set -a; . "${ENV:-$ROOT/.env}"; set +a
TEAM=$FASTLANE_TEAM_ID

echo "== build in $WORK"
rsync -a --exclude build --exclude .git --exclude '*.xcodeproj' "$ROOT/" "$WORK/src/"
cd "$WORK/src"
xcodegen generate
# one native build at a time on this Mac
/usr/bin/lockf -k "$HOME/Library/Caches/fm-native-build.lock" nice \
  xcodebuild -project ztOSMirror.xcodeproj -scheme ztOSMirror -configuration Release \
  -derivedDataPath "$WORK/dd" -archivePath "$WORK/app.xcarchive" archive -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" > "$WORK/archive.log" 2>&1 || { tail -40 "$WORK/archive.log"; exit 1; }

cat > "$WORK/export.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>signingStyle</key><string>automatic</string>
<key>teamID</key><string>$TEAM</string>
<key>destination</key><string>export</string>
</dict></plist>
EOF
xcodebuild -exportArchive -archivePath "$WORK/app.xcarchive" -exportOptionsPlist "$WORK/export.plist" \
  -exportPath "$WORK/export" -allowProvisioningUpdates > "$WORK/export.log" 2>&1 || { tail -40 "$WORK/export.log"; exit 1; }
APP="$WORK/export/ztOS Mirror.app"

echo "== notarize"
ditto -c -k --keepParent "$APP" "$WORK/app.zip"
xcrun notarytool submit "$WORK/app.zip" --apple-id "$FASTLANE_USER" --team-id "$TEAM" \
  --password "$FASTLANE_APPLE_APPLICATION_SPECIFIC_PASSWORD" --wait | tee "$WORK/notary.log" | grep -E "status|id:" | sort -u
grep -q "status: Accepted" "$WORK/notary.log"
xcrun stapler staple "$APP"

echo "== disk image"
mkdir -p "$ROOT/build"
"$ROOT/scripts/dmg.sh" "$APP" "$ROOT/build/ztOS-Mirror.dmg" "$ROOT/assets/background.png"
echo "== done: $ROOT/build/ztOS-Mirror.dmg"
