#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  echo "This script needs macOS with Xcode."
  exit 1
fi
if ! command -v xcodegen >/dev/null; then
  if ! command -v brew >/dev/null; then
    echo "Install XcodeGen (brew install xcodegen) and retry."
    exit 1
  fi
  brew install xcodegen
fi
bash tools/prepare-vendor.sh
TAG="b13359"
if [[ ! -f "Frameworks/llama.xcframework/Info.plist" ]]; then
  mkdir -p Frameworks
  TEMP="$(mktemp -d)"
  trap 'rm -rf "$TEMP"' EXIT
  curl -fL --connect-timeout 20 --max-time 180 --retry 3 --retry-max-time 360 "https://github.com/ggml-org/llama.cpp/releases/download/${TAG}/llama-${TAG}-xcframework.zip" -o "$TEMP/llama.zip"
  unzip -q "$TEMP/llama.zip" -d "$TEMP/extracted"
  FRAMEWORK="$(find "$TEMP/extracted" -type d -name llama.xcframework -print -quit)"
  [[ -n "$FRAMEWORK" ]] || { echo "llama.xcframework not found in release"; exit 1; }
  ditto "$FRAMEWORK" "Frameworks/llama.xcframework"
fi
python3 tools/make-icon.py
mkdir -p ELIS/Assets.xcassets/LaunchMark.imageset
sips -z 220 220 ELIS/Assets.xcassets/AppIcon.appiconset/ELIS.png --out ELIS/Assets.xcassets/LaunchMark.imageset/LaunchMark.png >/dev/null
xcodegen generate --spec project.yml
