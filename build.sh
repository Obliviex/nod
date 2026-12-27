#!/bin/bash
# Builds "build/Nod.app" and build/Nod.dmg.
set -euo pipefail
cd "$(dirname "$0")"
app="build/Nod.app"
rm -rf build
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/icon.iconset
swiftc -O -parse-as-library -swift-version 5 -enable-bare-slash-regex -target arm64-apple-macosx26.0 Style.swift App.swift Windows.swift Pill.swift Unlock.swift Chime.swift Vault.swift Faces.swift Camera.swift Places.swift Update.swift -o "$app/Contents/MacOS/Nod"
echo 'import CoreML; import Foundation
let a = CommandLine.arguments; try FileManager.default.moveItem(at: MLModel.compileModel(at: URL(fileURLWithPath: a[1])), to: URL(fileURLWithPath: a[2]))' > build/model.swift
swift build/model.swift AuraFace.mlpackage "$app/Contents/Resources/AuraFace.mlmodelc"
swift icon.swift build/icon.png
swift sound.swift "$app/Contents/Resources/unlock.wav"
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon.png --out "build/icon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon.png --out "build/icon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns build/icon.iconset -o "$app/Contents/Resources/icon.icns"
rm -rf build/icon.iconset build/model.swift
cp Info.plist "$app/Contents/Info.plist"
cp THIRD-PARTY.md LICENSE-AuraFace.txt "$app/Contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

mkdir build/dmg
ditto "$app" build/dmg/Nod.app
ln -s /Applications build/dmg/Applications
hdiutil create -quiet -volname Nod -srcfolder build/dmg -fs HFS+ -format UDZO build/Nod.dmg
rm -rf build/dmg
shasum -a 256 build/Nod.dmg
