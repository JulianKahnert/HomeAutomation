#!/bin/bash
# Writes the table of HomeKit type UUIDs (all HMCharacteristicType... and HMServiceType... constants).
# HomeKit is Mac Catalyst only, so a small program is built for Mac Catalyst and run to read the values.
# Usage: scripts/generate-homekit-types.sh [output file]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="${1:-$root/Sources/HAHomeKitModels/Generated/HomeKitTypes.generated.swift}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

headers="$(xcrun --sdk iphoneos --show-sdk-path)/System/Library/Frameworks/HomeKit.framework/Headers"
grep -Eho 'const HM(Characteristic|Service)Type[A-Za-z0-9_]+' "$headers"/*.h | sed 's/.*const //' | sort -u > "$work/names.txt"
{
  echo 'import HomeKit'
  echo 'let all: [(String, String)] = ['
  sed 's/.*/  ("&", &),/' "$work/names.txt"
  echo ']'
} > "$work/constants.swift"

mac="$(xcrun --sdk macosx --show-sdk-path)"
swiftc -target arm64-apple-ios18.0-macabi -sdk "$mac" -Fsystem "$mac/System/iOSSupport/System/Library/Frameworks" \
  -suppress-warnings "$work/constants.swift" "$root/scripts/HomeKitTypeTable/main.swift" -o "$work/gen"
"$work/gen" > "$out"
