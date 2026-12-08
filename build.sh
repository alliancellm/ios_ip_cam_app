#!/bin/bash
# Mac'te çalıştır. Gerekli: Xcode, ldid (brew install ldid)
set -e
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
rm -rf build && mkdir -p build/CamApp.app
xcrun --sdk iphoneos swiftc -sdk "$SDK" -target arm64-apple-ios15.0 -O -parse-as-library \
  -o build/CamApp.app/CamApp Sources/*.swift
cp Info.plist build/CamApp.app/Info.plist
ldid -Cadhoc -Sentitlements.plist build/CamApp.app/CamApp
# TrollStore için ipa:
mkdir -p build/Payload && cp -R build/CamApp.app build/Payload/
(cd build && zip -qry CamApp.ipa Payload)
echo "OK: build/CamApp.app ve build/CamApp.ipa"
