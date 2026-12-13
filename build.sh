#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --arch arm64
app=.build/applecore.app/Contents
mkdir -p "$app/MacOS" "$app/Resources"
cp "$(swift build -c release --arch arm64 --show-bin-path)/applecore" "$app/MacOS/"
strip -x "$app/MacOS/applecore"
cp Info.plist "$app/"
cp applecore.icns "$app/Resources/"
codesign --force --sign - --timestamp=none .build/applecore.app
codesign --verify --strict .build/applecore.app
