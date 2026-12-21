#!/bin/bash
# Builds "build/Live Wallpapers.app" and the zip that goes on the Releases page.
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:-1.0.0}"
minimum_macos="13.0"
app="build/Live Wallpapers.app"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

for arch in arm64 x86_64; do
    swiftc -O -target "$arch-apple-macos$minimum_macos" wallpaper.swift LiveScene.swift -o "build/wallpaper-$arch"
done
lipo -create build/wallpaper-arm64 build/wallpaper-x86_64 -output "$app/Contents/MacOS/Live Wallpapers"

cp -R Scenes "Koi Pond v5" "$app/Contents/Resources/"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Live Wallpapers</string>
    <key>CFBundleIdentifier</key><string>io.github.4d1t-codezz.live-wallpapers</string>
    <key>CFBundleName</key><string>Live Wallpapers</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>$minimum_macos</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Finder metadata makes codesign refuse the bundle.
xattr -cr "$app"
# Ad-hoc signature: Apple silicon will not run unsigned code, and there is no Developer ID for this project.
codesign --force --sign - "$app"
codesign --verify --strict "$app"

ditto -c -k --keepParent "$app" "build/Live-Wallpapers.zip"
echo "Built $app and build/Live-Wallpapers.zip"
