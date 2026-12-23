#!/bin/bash
# Run on macOS or GitHub Actions macos-latest.
# Requirements: Xcode, ldid (brew install ldid)
set -euo pipefail

SDK=$(xcrun --sdk iphoneos --show-sdk-path)
rm -rf build
mkdir -p build/CamApp.app

xcrun --sdk iphoneos swiftc \
  -sdk "$SDK" \
  -target arm64-apple-ios15.0 \
  -O -whole-module-optimization \
  -parse-as-library \
  -o build/CamApp.app/CamApp \
  Sources/*.swift

cp Info.plist build/CamApp.app/Info.plist
ldid -Cadhoc -Sentitlements.plist build/CamApp.app/CamApp

# Build IPA package for TrollStore / jailbreak:
mkdir -p build/Payload
cp -R build/CamApp.app build/Payload/
(cd build && zip -qry CamApp.ipa Payload)

echo "OK: build/CamApp.app and build/CamApp.ipa"
