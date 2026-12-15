#!/bin/bash
# Genera il progetto Xcode con XcodeGen e compila Orderly.app (arm64, Debug).
set -euo pipefail
cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null || { echo "Installa XcodeGen: brew install xcodegen"; exit 1; }
xcodegen generate

xcodebuild \
  -project Orderly.xcodeproj \
  -scheme Orderly \
  -configuration "${CONFIGURATION:-Debug}" \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build \
  build

echo "App: build/Build/Products/${CONFIGURATION:-Debug}/Orderly.app"
