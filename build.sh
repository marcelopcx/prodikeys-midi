#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
APP_NAME="ProdikeysMIDI"
HELPER_NAME="prodikeys-usb-helper"
BUILD_DIR="$SCRIPT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"

mkdir -p "$MACOS_DIR" "$CONTENTS/Resources"

# Para regenerarlo: swift Resources/make-icon.swift X.iconset && iconutil -c icns X.iconset -o Resources/AppIcon.icns
cp "$SCRIPT_DIR/Resources/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"

# Binario universal (Apple Silicon e Intel) que abre desde macOS 13.
MIN_MACOS="13.0"
ARCHS=(arm64 x86_64)
TMP_DIR="$BUILD_DIR/obj"
mkdir -p "$TMP_DIR"

SWIFT_SOURCES=(
    "$SCRIPT_DIR/Sources/ProdikeysHID.swift"
    "$SCRIPT_DIR/Sources/USBBridgeClient.swift"
    "$SCRIPT_DIR/Sources/QWERTYForwarder.swift"
    "$SCRIPT_DIR/Sources/MIDIBridge.swift"
    "$SCRIPT_DIR/Sources/BuiltInSynth.swift"
    "$SCRIPT_DIR/Sources/ProdikeysViewModel.swift"
    "$SCRIPT_DIR/Sources/ProdikeysPopoverView.swift"
    "$SCRIPT_DIR/Sources/AppDelegate.swift"
    "$SCRIPT_DIR/Sources/main.swift"
)

for ARCH in $ARCHS; do
    echo "Compilando $HELPER_NAME ($ARCH)..."
    clang -O2 -fobjc-arc -target "$ARCH-apple-macos$MIN_MACOS" \
        "$SCRIPT_DIR/Sources/USBHelper.m" \
        -o "$TMP_DIR/$HELPER_NAME-$ARCH" \
        -framework Foundation \
        -framework IOKit \
        -framework IOUSBHost

    echo "Compilando $APP_NAME ($ARCH)..."
    swiftc -O -target "$ARCH-apple-macos$MIN_MACOS" \
        -module-cache-path "$TMP_DIR/module-cache-$ARCH" \
        $SWIFT_SOURCES \
        -o "$TMP_DIR/$APP_NAME-$ARCH" \
        -framework AppKit \
        -framework SwiftUI \
        -framework Combine \
        -framework CoreGraphics \
        -framework ApplicationServices \
        -framework CoreMIDI \
        -framework AVFoundation \
        -framework AudioToolbox
done

lipo -create "$TMP_DIR/$HELPER_NAME-arm64" "$TMP_DIR/$HELPER_NAME-x86_64" -output "$MACOS_DIR/$HELPER_NAME"
lipo -create "$TMP_DIR/$APP_NAME-arm64" "$TMP_DIR/$APP_NAME-x86_64" -output "$MACOS_DIR/$APP_NAME"
rm -rf "$TMP_DIR"

cat > "$CONTENTS/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>es</string>
    <key>CFBundleExecutable</key>
    <string>ProdikeysMIDI</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>me.marcelopcx.prodikeys-midi</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ProdikeysMIDI</string>
    <key>CFBundleDisplayName</key>
    <string>Prodikeys MIDI</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_BUNDLE"
echo "Listo: $APP_BUNDLE"
