#!/bin/bash
# Builds, installs to ~/Applications and starts Mouse Control.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
DEST="$HOME/Applications/MouseControl.app"
osascript -e 'tell application id "local.mousecontrol" to quit' >/dev/null 2>&1 || true
sleep 1
pkill -x MouseControl 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R build/MouseControl.app "$DEST"
open "$DEST"
echo "Installed to $DEST"
