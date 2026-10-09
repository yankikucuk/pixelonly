#!/usr/bin/env bash
# Builds PixelOnly.app from the Swift package.
#
# Usage: scripts/build-app.sh [--install]
#   --install  also copies the app into ~/Applications
#
# The app is signed ad hoc, which is enough to run it on this Mac. Signing
# with a Developer ID and notarising are only needed to hand it to others.
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app_bundle="$project_root/build/PixelOnly.app"

cd "$project_root"
swift build --configuration release --arch arm64
binary_dir="$(swift build --configuration release --arch arm64 --show-bin-path)"

rm -rf "$app_bundle"
mkdir -p "$app_bundle/Contents/MacOS" "$app_bundle/Contents/Resources"
cp "$binary_dir/PixelOnly" "$app_bundle/Contents/MacOS/PixelOnly"
cp "$project_root/Resources/Info.plist" "$app_bundle/Contents/Info.plist"

# Compile the layered Icon Composer icon into Assets.car (Liquid Glass icon).
# actool also writes AppIcon.icns for macOS releases before 26; the app needs
# macOS 27, which reads the icon from Assets.car, so the .icns is dropped.
xcrun actool "$project_root/Resources/AppIcon.icon" \
    --compile "$app_bundle/Contents/Resources" \
    --app-icon AppIcon \
    --platform macosx \
    --minimum-deployment-target 27.0 \
    --output-partial-info-plist "$project_root/build/AppIcon-partial.plist" \
    >/dev/null
rm -f "$app_bundle/Contents/Resources/AppIcon.icns"
codesign --force --sign - --timestamp=none "$app_bundle"

echo "Built $app_bundle"

if [[ "${1:-}" == "--install" ]]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/PixelOnly.app"
    cp -R "$app_bundle" "$HOME/Applications/PixelOnly.app"
    echo "Installed $HOME/Applications/PixelOnly.app"
fi
