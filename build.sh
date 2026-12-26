#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
bin="$(swift build -c release --show-bin-path)"
mkdir -p build
stage="$(mktemp -d "$PWD/build/.stage.XXXXXX")"
app="$stage/DuetBar.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
install -m 755 "$bin/DuetBar" "$app/Contents/MacOS/DuetBar"
cp Resources/Info.plist "$app/Contents/Info.plist"
xcrun actool "$PWD/Resources/DuetBar.icon" --app-icon DuetBar \
  --platform macosx --minimum-deployment-target 27.0 --target-device mac \
  --output-partial-info-plist "$stage/IconInfo.plist" \
  --compile "$app/Contents/Resources" --output-format human-readable-text
codesign --force --sign - "$app"
codesign --verify --strict "$app"
# Do not update a live executable or leave an old asset catalog in the bundle.
if [[ -e build/DuetBar.app ]]; then
    mv build/DuetBar.app "$stage/previous.app"
fi
mv "$app" build/DuetBar.app
rm -rf "$stage"
echo "Built $PWD/build/DuetBar.app"
