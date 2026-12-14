#!/bin/bash
set -euo pipefail
files=(submodules/TelegramCore/Sources/Settings/AyuMessageFilters.swift
       submodules/TelegramCore/Sources/Settings/AyuAndroidFilterImport.swift
       tools/ayu-message-filter-check/main.swift)
source_file=submodules/AyuRegex/Sources/AyuRegex.c
header=submodules/AyuRegex/PublicHeaders/AyuRegex.h
if [[ -z "${1:-}" ]]; then
dir=$(mktemp -d)
cp "$header" "$dir/"
echo 'module AyuRegex { header "AyuRegex.h" export * }' > "$dir/module.modulemap"
flags=(-std=c11 -O2 -Wall -Wextra -Werror -I "$dir")
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=15.0 -isysroot "$sdk" \
  "${flags[@]}" -dynamiclib "$source_file" -licucore -o "$dir/libAyuRegex.dylib"
python3 build-system/Make/ICUImportCheck.py "$dir/libAyuRegex.dylib"
xcrun --sdk iphoneos swiftc -target arm64-apple-ios15.0 -sdk "$sdk" -I "$dir" \
  -warnings-as-errors -typecheck "${files[@]}"
xcrun --sdk macosx clang "${flags[@]}" -c "$source_file" -o "$dir/AyuRegex.o"
xcrun --sdk macosx swiftc -I "$dir" "$dir/AyuRegex.o" -licucore \
  -warnings-as-errors "${files[@]}" -o "$dir/filter-check"
"$dir/filter-check"

# Run the same XCTest methods as the app targets for model-only behavior.
pkg="$dir/filter-tests"
else
    pkg=$1
    [[ -f "$pkg/Package.swift" ]]
fi
mkdir -p "$pkg"/{Sources/{AyuRegex/include,TelegramCore,SettingsUI},Tests/FilterTests}
cp "$source_file" "$pkg/Sources/AyuRegex/"
cp "$header" "$pkg/Sources/AyuRegex/include/"
cp "${files[0]}" "${files[1]}" "$pkg/Sources/TelegramCore/"
cp submodules/TelegramCore/Tests/AyuAndroidFilterImportTests.swift \
   submodules/SettingsUI/Tests/AyuFilterBatchTests.swift "$pkg/Tests/FilterTests/"
# The one method that stores a PreferencesEntry needs the simulator's Postbox.
python3 - "$pkg" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
switch = Path("submodules/TelegramCore/Tests/AyuMessageFilterSwitchTests.swift").read_text()
a = switch.index("    func testPausedSettingsKeepHiddenSenderIdsInPostbox")
b = switch.index("    func testOlderSettings", a)
assert switch[a:b].count("func test") == 1
(root/"Tests/FilterTests/AyuMessageFilterSwitchTests.swift").write_text(
    (switch[:a]+switch[b:]).replace("import Postbox\n",""))
batch = Path("submodules/SettingsUI/Sources/AyuFilterBatch.swift").read_text()
body = batch[batch.index("enum AyuFilterBatch {"):batch.index("private func ayuFilterCleanupPreview")]
# Include the app's URL and form builders without UIKit or any network calls.
exchange = Path("submodules/SettingsUI/Sources/AyuAndroidFilterImportUI.swift").read_text()
for name in ("ayuFilterClipboardLink", "ayuFilterPublicationRequest", "ayuPublishedFilterLink"):
    start = exchange.index("func " + name + "(")
    body += "\n" + exchange[start:exchange.index("\n}", start)+2] + "\n"
(root/"Sources/SettingsUI/Batch.swift").write_text("import Foundation\nimport TelegramCore\n"+body)
PY
if [[ -n "${1:-}" ]]; then exit 0; fi
cat > "$pkg/Package.swift" <<'EOF'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "FilterTests", platforms: [.macOS(.v12)], targets: [
    .target(name: "AyuRegex", linkerSettings: [.linkedLibrary("icucore")]),
    .target(name: "TelegramCore", dependencies: ["AyuRegex"]),
    .target(name: "SettingsUI", dependencies: ["TelegramCore"]),
    .testTarget(name: "FilterTests", dependencies: ["TelegramCore", "SettingsUI"])
])
EOF
xcrun --sdk macosx swift test --package-path "$pkg" --jobs 3
