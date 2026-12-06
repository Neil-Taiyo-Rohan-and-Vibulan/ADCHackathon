#!/usr/bin/env bash
# Runs all automated checks available on this machine. No hardcoded simulator names.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "== Core unit tests (swift test, macOS host) =="
if ! out="$(cd Packages/TerpFinderCore && swift test 2>&1)"; then
  echo "$out" | tail -20; echo "CORE TESTS FAILED"; exit 1
fi
echo "$out" | grep -E "Executed .* tests" | tail -1

echo "== iOS app build =="
if xcodebuild -showdestinations -project TerpFinder.xcodeproj -scheme TerpFinder 2>/dev/null | grep -q "platform:iOS,"; then
  xcodebuild -project TerpFinder.xcodeproj -scheme TerpFinder -destination 'generic/platform=iOS' \
    -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | sort -u
else
  echo "iOS platform not installed in Xcode; falling back to swiftc type-check against the iOS SDK."
  tmp="$(mktemp -d)"
  printf 'import Foundation\nextension Bundle { static var module: Bundle { .main } }\n' > "$tmp/BundleStub.swift"
  xcrun -sdk iphoneos swiftc -target arm64-apple-ios17.0 -emit-module -module-name TerpFinderCore \
    -emit-module-path "$tmp/TerpFinderCore.swiftmodule" -parse-as-library \
    Packages/TerpFinderCore/Sources/TerpFinderCore/*.swift "$tmp/BundleStub.swift"
  xcrun -sdk iphoneos swiftc -target arm64-apple-ios17.0 -typecheck -I "$tmp" TerpFinder/*/*.swift
  rm -rf "$tmp"
  echo "TYPECHECK SUCCEEDED (not a full Xcode build)"
fi

echo "== Unit tests on first available iPhone simulator =="
SIM="$(xcrun simctl list devices available -j | python3 -c "import json,sys
d=json.load(sys.stdin)['devices']
print(next((x['udid'] for k,v in d.items() if 'iOS' in k for x in v if x['name'].startswith('iPhone')),''))")"
if [ -n "$SIM" ]; then
  xcodebuild test -project TerpFinder.xcodeproj -scheme TerpFinder -destination "id=$SIM" \
    -derivedDataPath build/DerivedData 2>&1 | grep -E "error:|Executed .* tests|TEST (SUCCEEDED|FAILED)" | tail -2
else
  echo "No iPhone simulator runtime installed; skipped."
fi
