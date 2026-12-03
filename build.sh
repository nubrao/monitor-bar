#!/bin/zsh
set -euo pipefail

cd "${0:A:h}"
APP="build/MonitorBar.app"
DEST="$HOME/Applications/MonitorBar.app"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

xcrun swiftc -O -swift-version 5 \
  -target "$(uname -m)-apple-macosx13.0" \
  -framework AppKit -framework SwiftUI -framework ServiceManagement \
  Sources/*.swift -o "$APP/Contents/MacOS/MonitorBar"

codesign --force --sign - "$APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x MonitorBar 2>/dev/null || true
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  touch "$DEST"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
  open "$DEST"
  echo "instalado em $DEST"
else
  echo "gerado em $APP (use --install para instalar e abrir)"
fi
