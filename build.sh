#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
dest="$(mktemp -d)"
# Run pure calculations with the host Swift runtime before cross-compiling.
printf 'import Foundation\n' > "$dest/selfcheck.swift"
awk '/^func segmentSize/{keep=1} /^func temperature/{exit} keep' Lab.swift >> "$dest/selfcheck.swift"
awk '/^enum WireFormat/{keep=1} /^.. END WIRE FORMAT/{exit} keep' Lab.swift >> "$dest/selfcheck.swift"
cat >> "$dest/selfcheck.swift" <<'CHECK'
precondition(median([]) == 0 && median([30,96,94]) == 94 && median([1,3]) == 2)
precondition(segmentSize(250700000,3,1000) == 83566666)
precondition(segmentSize(8000000000,5,1000) == 1000000000)
precondition(segmentSize(0,1,1000) == 0)
precondition(delta("A","A\nB") == "+ B")
let row = ResultRow(lane:1,block:8,bytes:4000000000,offset:0,elapsed:20,first:0.1,points:[],repeatRead:false)
precondition(row.speed == 200 && row.csv.split(separator:",").count == 9)
let encoded = try JSONEncoder().encode(row)
let decoded = try JSONDecoder().decode(ResultRow.self,from:encoded)
precondition(decoded.bytes == row.bytes)
for t in WireFormat.durations {
    let h = WireFormat.header("123456",t)
    precondition(h.count == 12 && WireFormat.parse(h,"123456") == t)
    precondition(WireFormat.parse(h,"123455") == nil)
}
let report = WireFormat.packet(60000000000,60000000)
precondition(WireFormat.decode(report)?.0 == 60000000000)
precondition(WireFormat.decode(report)?.1 == 60)
precondition(WireFormat.decode(Data()) == nil)
print("CableLab statistics and wire protocol OK")
CHECK
xcrun --sdk macosx swift "$dest/selfcheck.swift"
app="$dest/Payload/CableLab.app"
mkdir -p "$app"
cp Info.plist "$app/"
plutil -lint "$app/Info.plist"
xcrun --sdk iphoneos clang -fobjc-arc -fmodules -target arm64-apple-ios16.0 -isysroot "$sdk" -c Reader.m -o "$dest/Reader.o"
xcrun --sdk iphoneos swiftc -swift-version 5 -parse-as-library -O -target arm64-apple-ios16.0 -sdk "$sdk" -import-objc-header Bridge.h Lab.swift "$dest/Reader.o" -framework ImageCaptureCore -framework Network -framework UIKit -framework Foundation -Xlinker -rpath -Xlinker @executable_path/Frameworks -o "$app/CableLab"
out="$PWD/CableLab-unsigned.ipa"
(cd "$dest" && zip -qr CableLab-unsigned.ipa Payload && cp CableLab-unsigned.ipa "$out")
unzip -t "$out"
