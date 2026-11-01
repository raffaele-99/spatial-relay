#!/bin/bash
set -euo pipefail

SPATIAL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SPATIAL_DESTINATION="$HOME/Applications/Spatial Relay.app"

if /usr/bin/pgrep -x "Spatial Relay" >/dev/null; then
  printf 'Quit Spatial Relay before installing a new build.\n' >&2
  exit 1
fi

xcodebuild -quiet \
  -project "$SPATIAL_ROOT/SpatialRelay.xcodeproj" \
  -scheme SpatialRelay \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$SPATIAL_ROOT/build" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  DEVELOPMENT_TEAM= \
  build

/usr/bin/codesign --verify --deep --strict "$SPATIAL_ROOT/build/Build/Products/Release/Spatial Relay.app"
/bin/mkdir -p "$HOME/Applications"
/usr/bin/ditto "$SPATIAL_ROOT/build/Build/Products/Release/Spatial Relay.app" "$SPATIAL_DESTINATION"
/usr/bin/codesign --verify --deep --strict "$SPATIAL_DESTINATION"
printf 'Installed %s\n' "$SPATIAL_DESTINATION"
