#!/bin/bash
# Run from a checkout with Xcode selected. Each package contains copies of the
# unmodified production files. No signing, dependencies, app or simulator.
set -euo pipefail
cd "$(dirname "$0")/../.."
stage=${1:-}
if [[ -z "$stage" ]]; then
    work=$(mktemp -d "${TMPDIR:-/tmp}/ayu-isolated.XXXXXXXX")
    trap 'rm -rf -- "$work"' EXIT
    ios_sdk=$(xcrun --sdk iphoneos --show-sdk-path)
else
    work=$stage
    [[ -f "$work/Package.swift" ]]
fi
components=submodules/TelegramUI/Components
failed=""

check_module() {
    local module=$1
    local pkg="$work/$module"
    if [[ -n "$stage" ]]; then pkg=$stage; fi
    local src="$pkg/Sources/$module"
    local tests="$pkg/Tests/${module}Tests"
    shift
    mkdir -p "$src" "$tests"
    for path in "$@"; do
        case "$path" in
            *Tests.swift) cp "$path" "$tests/" ;;
            *.swift) cp "$path" "$src/" ;;
            *) echo "Unknown input $path" >&2; exit 1 ;;
        esac
    done
    if [[ -n "$stage" ]]; then return 0; fi

    cat > "$pkg/Package.swift" <<EOF
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "$module",
    platforms: [.macOS(.v12)],
    targets: [
        .target(name: "$module"),
        .testTarget(name: "${module}Tests", dependencies: ["$module"])
    ]
)
EOF
    # Match the minimum iOS version and strict diagnostics in the BUILD files.
    echo "::group::$module · iPhoneOS"
    if ! xcrun --sdk iphoneos swiftc -target arm64-apple-ios15.0 -sdk "$ios_sdk" \
        -swift-version 5 -warnings-as-errors -parse-as-library -module-name "$module" \
        -typecheck "$src"/*.swift; then
        failed="$failed $module/iOS"
    fi
    echo "::endgroup::"
    # Run every suite even if an earlier target failed to compile.
    echo "::group::$module · macOS XCTest"
    if ! xcrun --sdk macosx swift test --package-path "$pkg" --jobs 3; then
        failed="$failed $module/XCTest"
    fi
    echo "::endgroup::"
}

check_module SettingsUI \
    submodules/SettingsUI/Sources/AyuPlugin{Catalog,Compatibility,JavaString,Library,Template,TextRule}.swift \
    submodules/SettingsUI/Tests/AyuPlugin*Tests.swift
check_module ChatTextInputPanelNode \
    "$components/Chat/ChatTextInputPanelNode"/{Sources/ChatComposerCalculator,Tests/ChatComposerCalculatorTests}.swift
check_module NewsFeedSupport \
    "$components/News/NewsFeedSupport"/{Sources/NewsLocalCategory,Tests/NewsLocalCategoryTests}.swift
check_module ChatListV2Model \
    "$components/ChatList/ChatListV2Model"/{Sources,Tests}/*.swift
check_module TelegramCore \
    submodules/TelegramCore/Sources/Settings/AyuLinkPreviews.swift \
    tools/ayu-preflight/AyuLinkPreviewTests.swift

if [[ -n "$failed" ]]; then
    echo "::error::Failed checks:$failed"
    exit 1
fi
