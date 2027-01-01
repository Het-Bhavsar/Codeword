#!/bin/bash
# Runs the chat app from a Mac. Installs nothing by itself.
#   ./run-on-mac.sh            in the iPhone simulator
#   ./run-on-mac.sh iphone     on an iPhone connected by cable
set -euo pipefail
cd "$(dirname "$0")"

missing=0
need() {
  command -v "$1" > /dev/null && return
  echo "Missing: $1. Get it with: $2"
  missing=1
}
need flutter "brew install --cask flutter"
need rustup "see https://rustup.rs"
if ! xcodebuild -version > /dev/null 2>&1; then
  echo "Missing: Xcode. Install it from the App Store, open it once, then run:"
  echo "  sudo xcode-select -s /Applications/Xcode.app"
  missing=1
fi
[ "$missing" = 0 ] || exit 1

flutter/mesh_ble/build-rust.sh ios
cd flutter/app
flutter pub get

if [ "${1:-}" = iphone ]; then
  echo "Choose your iPhone if asked."
  # A release build also opens later, without the cable.
  flutter run --release
else
  booted() { xcrun simctl list devices booted | grep -Eo '[0-9A-F-]{36}' | head -1 || true; }
  id=$(booted)
  if [ -z "$id" ]; then
    id=$(xcrun simctl list devices available | grep iPhone | grep -Eo '[0-9A-F-]{36}' | head -1 || true)
    [ -n "$id" ] || { echo "No iPhone simulator. Add one in Xcode > Settings > Components."; exit 1; }
    xcrun simctl boot "$id"
  fi
  open -a Simulator
  flutter run -d "$id"
fi
