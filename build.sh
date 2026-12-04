#!/bin/bash
# Builds build/WiFiScanner.app and the build/wifiscan command-line wrapper.
# Needs only the Xcode Command Line Tools:  xcode-select --install
set -euo pipefail
cd "$(dirname "$0")"

APP="build/WiFiScanner.app"
ARCH="$(uname -m)"   # arm64 (Apple silicon) or x86_64 (Intel)

echo "==> Compiling for $ARCH"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

xcrun swiftc \
  -O \
  -parse-as-library \
  -swift-version 5 \
  -module-name WifiScanTool \
  -target "${ARCH}-apple-macos13.0" \
  -framework CoreWLAN -framework CoreLocation -framework SwiftUI -framework AppKit \
  Sources/*.swift \
  -o "$APP/Contents/MacOS/WiFiScanner"

cp Resources/Info.plist "$APP/Contents/Info.plist"

echo "==> Signing (ad-hoc, for this Mac only)"
codesign --force --sign - "$APP"

# The CLI must run from inside the .app so macOS applies the app's
# Location Services permission to it.
cat > build/wifiscan <<WRAP
#!/bin/sh
exec "$(pwd)/$APP/Contents/MacOS/WiFiScanner" --cli "\$@"
WRAP
chmod +x build/wifiscan

echo
echo "Done."
echo "  App:  open $APP"
echo "  CLI:  ./build/wifiscan        (try --help, --json, --csv, --watch 2)"
