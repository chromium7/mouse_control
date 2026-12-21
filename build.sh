#!/bin/bash
# Builds build/MouseControl.app
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/MouseControl.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/MouseControl "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
echo "Built $APP"
