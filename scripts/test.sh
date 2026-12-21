#!/bin/bash
# Checks the app itself: kept chats, settings, shortcuts, the panel and version numbers.
# Uses a home folder of its own without T3, so nothing is sent to a model. SWIFTC_ARGS works as in build.sh.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/scrap-chat-test.XXXXXX")
trap 'rm -rf "${work:?}"' EXIT
cp Sources/ScrapChat/*.swift "$work/"
cp scripts/test.swift "$work/main.swift"
mkdir "$work/home"
# shellcheck disable=SC2086
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macos14.0" ${SWIFTC_ARGS:-} -module-name ScrapChat \
    -o "$work/scrap-chat-test" "$work"/*.swift
# Without the daemon, the settings the checks change are never saved to your account.
env -i CFFIXED_USER_HOME="$work/home" CFPREFERENCES_AVOID_DAEMON=1 HOME="$work/home" TMPDIR="${TMPDIR:-/tmp}" \
    PATH=/usr/bin:/bin "$work/scrap-chat-test"
