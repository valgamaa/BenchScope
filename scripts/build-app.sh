#!/bin/bash
# Builds BenchScope.app in ./build. Needs the Xcode command line tools and Homebrew.
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v brew >/dev/null 2>&1; then
    echo "Homebrew is required (https://brew.sh)." >&2
    exit 1
fi
BREW_PREFIX="$(brew --prefix)"
for pkg in libusb pkgconf; do
    brew list --versions "$pkg" >/dev/null 2>&1 || brew install "$pkg"
done
export PKG_CONFIG_PATH="${PKG_CONFIG_PATH:+$PKG_CONFIG_PATH:}$BREW_PREFIX/lib/pkgconfig"
export PATH="$BREW_PREFIX/bin:$PATH"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

APP=build/BenchScope.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN_DIR/BenchScope" "$APP/Contents/MacOS/BenchScope"

# Bundle libusb so the app keeps working if Homebrew changes.
LIBUSB_REF="$(otool -L "$APP/Contents/MacOS/BenchScope" | awk '/libusb-1\.0/ {print $1; exit}')"
if [ -n "$LIBUSB_REF" ]; then
    LIBUSB_FILE="$LIBUSB_REF"
    if [[ "$LIBUSB_FILE" == @* ]]; then LIBUSB_FILE="$BREW_PREFIX/lib/libusb-1.0.0.dylib"; fi
    cp -L "$LIBUSB_FILE" "$APP/Contents/Frameworks/libusb-1.0.0.dylib"
    chmod u+w "$APP/Contents/Frameworks/libusb-1.0.0.dylib"
    install_name_tool -id @rpath/libusb-1.0.0.dylib "$APP/Contents/Frameworks/libusb-1.0.0.dylib"
    install_name_tool -change "$LIBUSB_REF" @rpath/libusb-1.0.0.dylib "$APP/Contents/MacOS/BenchScope"
    install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/BenchScope" 2>/dev/null || true
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>BenchScope</string>
    <key>CFBundleDisplayName</key><string>BenchScope</string>
    <key>CFBundleIdentifier</key><string>local.benchscope.BenchScope</string>
    <key>CFBundleExecutable</key><string>BenchScope</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
</dict>
</plist>
PLIST

# Extended attributes (e.g. com.apple.provenance, Finder info) make codesign fail.
xattr -cr "$APP"
codesign --force --deep --sign - "$APP"
echo "Built $APP"
echo "Run it with: open $APP"
