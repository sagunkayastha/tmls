#!/bin/bash
# On a Mac: builds the unsigned tmls.ipa into $1 and checks it. The Rust library for
# aarch64-apple-ios must be built. $BUILD_NUMBER is the build number the app shows.
set -euo pipefail
out=$1
cd "$(dirname "$0")"
mkdir -p "$out/Payload"
xcodebuild build -project tmls.xcodeproj -scheme tmls -configuration Release -quiet \
  -destination "generic/platform=iOS" -derivedDataPath "$out/build" \
  -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation \
  CURRENT_PROJECT_VERSION="${BUILD_NUMBER:-1}" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
cp -R "$out/build/Build/Products/Release-iphoneos/tmls.app" "$out/Payload/"
(cd "$out" && zip -qry tmls.ipa Payload)

app=$out/Payload/tmls.app
value() { /usr/libexec/PlistBuddy -c "Print $1" "$app/Info.plist"; }
echo "bundle $(value CFBundleIdentifier) $(value CFBundleShortVersionString) build $(value CFBundleVersion), minimum $(value MinimumOSVersion), SDK $(value DTSDKName), devices $(value UIDeviceFamily | tr -d '\n')"
[ "$(value CFBundleIdentifier)" = dev.tmls.astra ]
[ "$(value CFBundleVersion)" = "${BUILD_NUMBER:-1}" ]
[ "$(value MinimumOSVersion)" = 26.0 ]
[ "$(lipo -archs "$app/tmls")" = arm64 ] && echo "arm64 only"
vtool -show-build "$app/tmls" | grep -E "platform|minos|sdk"
if [ -e "$app/PlugIns" ] || [ -e "$app/embedded.mobileprovision" ]; then echo "extension or profile inside"; exit 1; fi
if strings - "$app/tmls" | grep -E "/Users/[a-z]+/" | sed -E 's#(/Users/[a-z]+/[^/]+).*#\1#' | sort | uniq -c; then :; fi
unzip -l "$out/tmls.ipa"
