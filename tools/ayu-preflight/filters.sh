#!/bin/bash
set -euo pipefail
dir=$(mktemp -d)
cp submodules/AyuRegex/PublicHeaders/AyuRegex.h "$dir/"
echo 'module AyuRegex { header "AyuRegex.h" export * }' > "$dir/module.modulemap"
files=(submodules/TelegramCore/Sources/Settings/AyuMessageFilters.swift
       submodules/TelegramCore/Sources/Settings/AyuAndroidFilterImport.swift
       tools/ayu-message-filter-check/main.swift)
flags=(-std=c11 -O2 -Wall -Wextra -Werror -I "$dir")
source_file=submodules/AyuRegex/Sources/AyuRegex.c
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
