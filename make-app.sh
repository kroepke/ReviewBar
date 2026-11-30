#!/usr/bin/env bash
# Builds ReviewBar.app (menu-bar-only, no Dock icon) into ./build
set -euo pipefail
cd "$(dirname "$0")"

# Toolchain selection. In the macOS 27 SDK, SwiftUI's @State is a macro whose
# implementation (SwiftUIMacros plugin) ships only with Xcode, not the Command
# Line Tools. Prefer Xcode; otherwise build against the newest macOS 26 SDK
# that CLT still ships, where @State is a plain property wrapper.
if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" == */CommandLineTools ]]; then
  XCODE=$(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" 2>/dev/null | head -1 || true)
  if [[ -n "$XCODE" && -d "$XCODE/Contents/Developer" ]]; then
    export DEVELOPER_DIR="$XCODE/Contents/Developer"
    echo "Using Xcode toolchain: $DEVELOPER_DIR"
  elif [[ -z "${SDKROOT:-}" ]]; then
    CLT=/Library/Developer/CommandLineTools
    if ! ls "$CLT"/usr/lib/swift/host/plugins/*SwiftUIMacros* >/dev/null 2>&1; then
      SDK=$(ls -d "$CLT"/SDKs/MacOSX26.[0-9]*.sdk 2>/dev/null | sort -V | tail -1 || true)
      [[ -n "$SDK" ]] || SDK=$(ls -d "$CLT"/SDKs/MacOSX26.sdk 2>/dev/null || true)
      if [[ -z "$SDK" ]]; then
        echo "error: no Xcode and no macOS 26 SDK in $CLT; install Xcode" >&2
        exit 1
      fi
      export SDKROOT="$SDK"
      echo "No Xcode found; using Command Line Tools with $SDKROOT"
    fi
  fi
fi

swift build -c release

APP=build/ReviewBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/ReviewBar "$APP/Contents/MacOS/ReviewBar"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>            <string>ReviewBar</string>
  <key>CFBundleIdentifier</key>      <string>local.reviewbar.ReviewBar</string>
  <key>CFBundleExecutable</key>      <string>ReviewBar</string>
  <key>CFBundlePackageType</key>     <string>APPL</string>
  <key>CFBundleShortVersionString</key> <string>0.1</string>
  <key>CFBundleVersion</key>         <string>1</string>
  <key>LSMinimumSystemVersion</key>  <string>13.0</string>
  <key>LSUIElement</key>             <true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"   # ad-hoc signature, enough for local use
echo "Built $APP"
echo "Install:  cp -R $APP ~/Applications/ && open ~/Applications/ReviewBar.app"
