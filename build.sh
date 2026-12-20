#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
dest="$(mktemp -d)"
app="$dest/Payload/CableLab.app"
mkdir -p "$app"
cp Info.plist "$app/"
plutil -lint "$app/Info.plist"
xcrun --sdk iphoneos clang -fobjc-arc -fmodules -target arm64-apple-ios16.0 -isysroot "$sdk" -c Reader.m -o "$dest/Reader.o"
xcrun --sdk iphoneos swiftc -swift-version 5 -parse-as-library -O -target arm64-apple-ios16.0 -sdk "$sdk" -import-objc-header Bridge.h Lab.swift "$dest/Reader.o" -framework ImageCaptureCore -framework UIKit -framework Foundation -Xlinker -rpath -Xlinker @executable_path/Frameworks -o "$app/CableLab"
out="$PWD/CableLab-unsigned.ipa"
(cd "$dest" && zip -qr CableLab-unsigned.ipa Payload && cp CableLab-unsigned.ipa "$out")
unzip -t "$out"
