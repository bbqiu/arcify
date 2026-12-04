#!/bin/zsh
# Builds Arcify.app, runs the self-tests, and (with --install) installs it to ~/Applications.
set -euo pipefail
cd "${0:A:h}"

APP="build/Arcify.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

xcrun swiftc -O -target arm64-apple-macos14.0 \
  -framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement -lsqlite3 \
  Sources/*.swift -o "$APP/Contents/MacOS/Arcify"

cp Info.plist "$APP/Contents/Info.plist"
"$APP/Contents/MacOS/Arcify" --selftest

codesign --force --sign - --identifier com.bryanqiu.arcify "$APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x Arcify 2>/dev/null || true
  rm -rf ~/Applications/Arcify.app
  cp -R "$APP" ~/Applications/
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/Arcify.app
  open ~/Applications/Arcify.app
  echo "Installed and launched ~/Applications/Arcify.app"
fi
