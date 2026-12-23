#!/bin/bash
# Checks the app itself: kept chats, settings, shortcuts, the panel and version numbers.
# Uses a home folder of its own without T3, so nothing is sent to a model. SWIFTC_ARGS works as in build.sh.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/scrap-chat-test.XXXXXX")
trap 'rm -rf "${work:?}" "$HOME/Library/Preferences/scrap-chat-test.plist"' EXIT
cp Sources/ScrapChat/*.swift "$work/"
cp scripts/test.swift "$work/main.swift"
mkdir "$work/home"
# shellcheck disable=SC2086
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macos14.0" ${SWIFTC_ARGS:-} -module-name ScrapChat \
    -o "$work/scrap-chat-test" "$work"/*.swift
# Without a trackpad, such as on GitHub, macOS would always show scroll bars.
# It saves settings in your account even so. Without the daemon it does that right away, so they can be removed above.
env -i CFFIXED_USER_HOME="$work/home" CFPREFERENCES_AVOID_DAEMON=1 HOME="$work/home" TMPDIR="${TMPDIR:-/tmp}" \
    PATH=/usr/bin:/bin "$work/scrap-chat-test" -AppleShowScrollBars WhenScrolling
