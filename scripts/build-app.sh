#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
CONFIGURATION=release

usage() {
  echo "Usage: $0 [--debug]"
  echo "Build and ad-hoc sign dist/PulseBar.app. No installation or launch is performed."
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --debug) CONFIGURATION=debug ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

cd -- "$PROJECT_DIR"
xcrun --find swift >/dev/null
"$SCRIPT_DIR/build-macmon.sh"
"$SCRIPT_DIR/prepare-sparkle.sh"
swift build --configuration "$CONFIGURATION" --product PulseBar \
  -Xswiftc "-F$PROJECT_DIR/.build/updater" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks'
swift build --configuration "$CONFIGURATION" --product PulseBarFanHelper
BINARY_DIR="$(swift build --configuration "$CONFIGURATION" --show-bin-path)"
BINARY_PATH="$BINARY_DIR/PulseBar"
if [ ! -x "$BINARY_PATH" ]; then
  echo "Swift build did not produce an executable: $BINARY_PATH" >&2
  exit 1
fi

OUTPUT_DIR="$PROJECT_DIR/dist"
APP_PATH="$OUTPUT_DIR/PulseBar.app"
mkdir -p "$OUTPUT_DIR"
STAGING_DIR="$(mktemp -d "$OUTPUT_DIR/.pulsebar-build.XXXXXX")"
trap 'rm -rf -- "$STAGING_DIR"' EXIT
STAGED_APP="$STAGING_DIR/PulseBar.app"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources" "$STAGED_APP/Contents/Library/HelperTools" "$STAGED_APP/Contents/Library/LaunchDaemons"
cp "$BINARY_PATH" "$STAGED_APP/Contents/MacOS/PulseBar"
cp "$PROJECT_DIR/Resources/Info.plist" "$STAGED_APP/Contents/Info.plist"
cp "$PROJECT_DIR/Resources/ThirdPartyNotices.txt" "$STAGED_APP/Contents/Resources/ThirdPartyNotices.txt"
cp "$BINARY_DIR/PulseBarFanHelper" "$STAGED_APP/Contents/Library/HelperTools/PulseBarFanHelper"
cp "$PROJECT_DIR/Resources/com.local.pulsebar.fanhelper.plist" "$STAGED_APP/Contents/Library/LaunchDaemons/com.local.pulsebar.fanhelper.plist"

if [ "$CONFIGURATION" = release ]; then
  # Remove DWARF paths before signing the two local executables.
  xcrun strip -S "$STAGED_APP/Contents/MacOS/PulseBar" "$STAGED_APP/Contents/Library/HelperTools/PulseBarFanHelper"
fi

ICONSET_PATH="$STAGING_DIR/AppIcon.iconset"
swift "$SCRIPT_DIR/generate-icon.swift" "$ICONSET_PATH"
xcrun iconutil --convert icns "$ICONSET_PATH" --output "$STAGED_APP/Contents/Resources/AppIcon.icns"
plutil -lint "$STAGED_APP/Contents/Info.plist"
if [ -z "${PULSEBAR_SIGN_IDENTITY:-}" ]; then
  PULSEBAR_SIGN_IDENTITY="$(security find-identity -v -p codesigning | python3 -c 'import sys,re; text=sys.stdin.read(); found=re.findall(r"([A-Fa-f0-9]{40}) \"(?:Apple Development|Developer ID Application):[^\"]+\"",text); print(found[0] if found else "-")')"
fi
framework="$STAGED_APP/Contents/Frameworks/Sparkle.framework"
mkdir -p "$STAGED_APP/Contents/Frameworks"
ditto .build/updater/Sparkle.framework "$framework"
cp .build/updater/LICENSE "$STAGED_APP/Contents/Resources/Sparkle-LICENSE.txt"
timestamp=--timestamp=none
if [[ "$PULSEBAR_SIGN_IDENTITY" == "Developer ID Application:"* ]]; then timestamp=--timestamp; fi
for part in "$framework"/Versions/B/XPCServices/*.xpc "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app" "$framework"; do
  codesign --force --sign "$PULSEBAR_SIGN_IDENTITY" "$timestamp" --options runtime --preserve-metadata=entitlements "$part"
done
codesign --force --sign "$PULSEBAR_SIGN_IDENTITY" "$timestamp" --options runtime --identifier com.local.pulsebar.fanhelper "$STAGED_APP/Contents/Library/HelperTools/PulseBarFanHelper"
codesign --force --sign "$PULSEBAR_SIGN_IDENTITY" "$timestamp" --options runtime --identifier com.local.pulsebar "$STAGED_APP"
codesign --verify --deep --strict --verbose=1 "$STAGED_APP"

# Only replace this script's generated product. Never modify /Applications.
rm -rf -- "$APP_PATH"
mv -- "$STAGED_APP" "$APP_PATH"
printf 'Built %s (%s)\n' "$APP_PATH" "$CONFIGURATION"
