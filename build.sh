#!/bin/bash
# Builds Snowfall.app and "Snowfall Installer.pkg".
# Needs only the Xcode Command Line Tools (swiftc, pkgbuild, productbuild, iconutil).
set -euo pipefail
cd "$(dirname "$0")"

APP="Snowfall"
BID="app.snowfall.desktop"
VERSION="1.0"
BUILD="build"
DIST="dist"
APPDIR="$BUILD/$APP.app"

rm -rf "$BUILD" "$DIST"
mkdir -p "$BUILD" "$DIST"

echo "==> Compiling"
for arch in arm64 x86_64; do
  swiftc -O -wmo -swift-version 5 -enforce-exclusivity=unchecked \
    -target "$arch-apple-macos14.0" -module-name Snowfall \
    Sources/*.swift -o "$BUILD/Snowfall-$arch"
done
lipo -create "$BUILD/Snowfall-arm64" "$BUILD/Snowfall-x86_64" -output "$BUILD/Snowfall"

echo "==> Assembling $APP.app"
mkdir -p "$APPDIR/Contents/MacOS" "$APPDIR/Contents/Resources"
cp "$BUILD/Snowfall" "$APPDIR/Contents/MacOS/$APP"
cat > "$APPDIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP</string>
  <key>CFBundleDisplayName</key><string>$APP</string>
  <key>CFBundleIdentifier</key><string>$BID</string>
  <key>CFBundleExecutable</key><string>$APP</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.entertainment</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Let it snow.</string>
</dict>
</plist>
PLIST

echo "==> Drawing icons"
"$BUILD/Snowfall" --render-icon "$BUILD/AppIcon.iconset"
iconutil -c icns "$BUILD/AppIcon.iconset" -o "$APPDIR/Contents/Resources/AppIcon.icns"
"$BUILD/Snowfall" --render-installer-bg "$BUILD/installer-bg.png"

echo "==> Signing (ad-hoc)"
codesign --force --deep --sign - "$APPDIR"

echo "==> Building installer"
PKGROOT="$BUILD/pkgroot"
mkdir -p "$PKGROOT/Applications"
cp -R "$APPDIR" "$PKGROOT/Applications/"
pkgbuild --analyze --root "$PKGROOT" "$BUILD/component.plist" >/dev/null
# Always install into /Applications, even if another copy of the app exists elsewhere.
plutil -replace 0.BundleIsRelocatable -bool NO "$BUILD/component.plist"
plutil -replace 0.BundleIsVersionChecked -bool NO "$BUILD/component.plist"

mkdir -p "$BUILD/scripts" "$BUILD/resources"
cp pkg/scripts/preinstall pkg/scripts/postinstall "$BUILD/scripts/"
chmod +x "$BUILD/scripts/"*
cp pkg/resources/*.html "$BUILD/resources/"
cp "$BUILD/installer-bg.png" "$BUILD/resources/background.png"

pkgbuild --root "$PKGROOT" \
  --component-plist "$BUILD/component.plist" \
  --scripts "$BUILD/scripts" \
  --identifier "$BID.pkg" \
  --version "$VERSION" \
  --install-location / \
  "$BUILD/Snowfall-component.pkg"

productbuild --distribution pkg/distribution.xml \
  --resources "$BUILD/resources" \
  --package-path "$BUILD" \
  "$DIST/Snowfall Installer.pkg"

cp -R "$APPDIR" "$DIST/"
echo
echo "Done:"
echo "  $DIST/Snowfall Installer.pkg"
echo "  $DIST/$APP.app"
