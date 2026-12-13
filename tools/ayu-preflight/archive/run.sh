#!/usr/bin/env bash
# No Bazel, signing, network dependencies or real account data.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d -t ayu-room)"
python3 "$here/stage.py" "$work"
cd "$work"

# Check both unmodified codecs against the iPhone SDK, including their use
# of file protection. Postbox is limited to its ID declarations in this test.
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
ios=(xcrun --sdk iphoneos swiftc -target arm64-apple-ios15.0 -sdk "$sdk" -swift-version 5)
mkdir ios
"${ios[@]}" -emit-module -module-name Postbox Sources/Postbox/*.swift -emit-module-path ios/Postbox.swiftmodule
"${ios[@]}" -typecheck -module-name TelegramCore -I ios -I Sources/sqlcipher/include Sources/TelegramCore/*.swift

# SwiftPM's resource bundle contains only the four synthetic Android exports.
# Require the fixture and WAL tests to run, even if XCTest discovery changes.
if [[ -n "${AYU_TEST_OUTPUT:-}" ]]; then mkdir "$AYU_TEST_OUTPUT"; fi
xcrun --sdk macosx swift test --jobs 2 2>&1 | tee room-test.log
grep -Eq 'testAndroidExportsAndSingleChatRoundTrip.*passed' room-test.log
grep -Eq 'testCommittedEditAndTruncatedJournalOnEveryAndroidVersion.*passed' room-test.log
if [[ -n "${AYU_TEST_OUTPUT:-}" ]]; then
    cd "$AYU_TEST_OUTPUT"
    shasum -a 256 room{32,34,35,39}.sqlite
fi
