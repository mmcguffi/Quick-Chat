#!/bin/bash
# Makes build/scrap chat.app for this Mac.
#
#   SIGN_AS      a signing identity from your keychain. Without one, the app only runs on this Mac.
#   SWIFTC_ONLY  set to 1 to skip Swift Package Manager, for Macs where it doesn't work.
#   SWIFTC_ARGS  extra compiler options to use with SWIFTC_ONLY.
set -eu
cd "$(dirname "$0")/.."

mkdir -p build
if [ "${SWIFTC_ONLY:-}" = 1 ]; then
    program=build/ScrapChat
    # shellcheck disable=SC2086
    xcrun swiftc -O -wmo -swift-version 6 -target "$(uname -m)-apple-macos14.0" ${SWIFTC_ARGS:-} \
        -module-name ScrapChat -o "$program" Sources/ScrapChat/*.swift
else
    swift build --configuration release
    program=$(swift build --configuration release --show-bin-path)/ScrapChat
fi

# Put together beside the last good build, which is only replaced once this one is signed.
new=$(mktemp -d build/new.XXXXXX)
trap 'rm -rf "${new:?}"' EXIT
contents="$new/scrap chat.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$program" "$contents/MacOS/ScrapChat"
cp Resources/AppIcon.icns "$contents/Resources/"
cp Resources/Info.plist "$contents/"
if commits=$(git rev-list --count HEAD 2>/dev/null); then
    plutil -replace CFBundleVersion -string "$commits" "$contents/Info.plist"
fi
codesign --force --options runtime --sign "${SIGN_AS:--}" "$new/scrap chat.app"
codesign --verify --strict "$new/scrap chat.app"

rm -rf "build/scrap chat.app"
mv "$new/scrap chat.app" build/
echo "Made build/scrap chat.app"
