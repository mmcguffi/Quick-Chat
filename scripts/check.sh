#!/bin/bash
# Checks that a chat can read what is shared with it and nothing else.
#
#   scripts/check.sh          the reading rules, in a few seconds
#   scripts/check.sh models   also asks Claude and Codex to break them, through T3. Uses a little of each plan.
#
# Run the second one after an update to T3, Claude Code or Codex. SWIFTC_ARGS works as in build.sh.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/scrap-chat-check.XXXXXX")
trap 'rm -rf "${work:?}"' EXIT
cp scripts/check.swift "$work/main.swift"
source=Sources/ScrapChat
# shellcheck disable=SC2086
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macos14.0" ${SWIFTC_ARGS:-} -module-name ScrapChat -o "$work/check" \
    "$work/main.swift" $source/{T3*,ChatFolder,ChatTools,Destination,FileAccess,FileTools,KeptChat,ModelCatalog}.swift
"$work/check" "$@"
