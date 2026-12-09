#!/bin/bash
# Build PulseBar.app.  ./build.sh            → build/PulseBar.app
#                      ./build.sh --install  → also copy to ~/Applications and (re)start it
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/PulseBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/PulseBar "$APP/Contents/MacOS/PulseBar"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "built $APP"
if [[ "${1:-}" == "--install" ]]; then
  pkill -x PulseBar 2>/dev/null || true
  mkdir -p ~/Applications
  rm -rf ~/Applications/PulseBar.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/PulseBar.app
  echo "installed ~/Applications/PulseBar.app and started it"
fi
