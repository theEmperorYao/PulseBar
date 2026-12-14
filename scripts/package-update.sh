#!/bin/bash
# Build local release assets only. Publishing is a separate step.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/dist/PulseBar.app"
tools="$PWD/.build/updater/bin"
account=com.local.pulsebar.sparkle
info() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Contents/Info.plist"; }
codesign --verify --deep --strict "$app"
version=$(info CFBundleShortVersionString)
build=$(info CFBundleVersion)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]]
[[ "$(lipo -archs "$app/Contents/MacOS/PulseBar")" == arm64 ]]
[[ "$("$tools/generate_keys" --account "$account" -p)" == "$(info SUPublicEDKey)" ]] || { echo "Missing or mismatched PulseBar update key" >&2; exit 1; }
feed=$(info SUFeedURL)
[[ "$feed" == https://github.com/*/releases/latest/download/appcast.xml ]]
prefix="${feed%/latest/download/appcast.xml}/download/v$version/"
work=$(mktemp -d "$PWD/dist/.update.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/stage" "$work/assets"
ditto "$app" "$work/stage/PulseBar.app"
ln -s /Applications "$work/stage/Applications"
name=PulseBar-arm64.dmg
hdiutil create -quiet -srcfolder "$work/stage" -volname "PulseBar $version" -format UDZO "$work/assets/$name"
cd "$work/assets"
hdiutil verify "$name" >/dev/null
if [[ -n "${PULSEBAR_NOTARY_PROFILE:-}" ]]; then
  [[ "${PULSEBAR_SIGN_IDENTITY:-}" == "Developer ID Application:"* ]]
  codesign --timestamp --sign "$PULSEBAR_SIGN_IDENTITY" "$name"
  xcrun notarytool submit "$name" --keychain-profile "$PULSEBAR_NOTARY_PROFILE" --wait
  xcrun stapler staple "$name"
  xcrun stapler validate "$name"
fi
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 --download-url-prefix "$prefix" "$PWD"
"$tools/sign_update" --account "$account" --verify appcast.xml
sig=$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' appcast.xml)
[[ -n "$sig" && "$(xmllint --xpath 'string(//enclosure/@url)' appcast.xml)" == "$prefix$name" ]]
[[ "$(xmllint --xpath 'string(//*[local-name()="version"])' appcast.xml)" == "$build" ]]
"$tools/sign_update" --account "$account" --verify "$name" "$sig"
shasum -a 256 "$name" appcast.xml > SHA256SUMS
out="$work/../v$version-$build"
mkdir -p "$out"
cp "$name" appcast.xml SHA256SUMS "$out/"
echo "Prepared dist/v$version-$build"
