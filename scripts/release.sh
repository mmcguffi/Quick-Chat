#!/bin/bash
# Publishes the current commit as the next release: v1, v2, v3 and so on. GitHub runs this once the tests pass on main.
set -eu
cd "$(dirname "$0")/.."
last=$(git tag --list | sed -n 's/^v\([1-9][0-9]*\)$/\1/p' | sort -n | tail -1)
if [ -n "$last" ] && git merge-base --is-ancestor HEAD "v$last"; then
    echo "This commit is already in version $last."
    exit 0
fi
version=$((${last:-0} + 1))
VERSION=$version scripts/build.sh
[ "$(plutil -extract CFBundleShortVersionString raw "build/scrap chat.app/Contents/Info.plist")" = "$version" ]
zip="build/scrap-chat-$version.zip"
ditto -c -k --keepParent "build/scrap chat.app" "$zip"
# Makes the tag too, once the file is uploaded.
gh release create "v$version" "$zip" --target "$(git rev-parse HEAD)" --title "scrap chat $version" --generate-notes --notes \
    "To install or update, follow [INSTALL.md](https://github.com/mmcguffi/scrap-chat/blob/v$version/INSTALL.md), which builds the app on your Mac.

The zip is for Macs with Apple silicon. Apple hasn’t checked it, so macOS blocks it until you allow it in System Settings → Privacy & Security."
