#!/usr/bin/env bash
#
# build.sh – reproducible Universal build for bentō (Milestone M1)
#
# Produces build/bento.app containing an arm64 + x86_64 Universal Binary,
# valid Info.plist metadata (plutil) and an ad-hoc code signature (codesign).
#
# Requires: Command Line Tools (swift, lipo, codesign, plutil). No Xcode needed.
#
# Usage:
#   ./Scripts/build.sh          build, verify and launch the app
#   ./Scripts/build.sh --no-launch   build and verify only (do not launch)

set -euo pipefail

# --- Identity -----------------------------------------------------------------
APP_DISPLAY="bentō"                       # visible app name (CFBundleName)
EXECUTABLE="bento"                        # technical executable name
BUNDLE_ID="com.juanpablovargas.bento"
VERSION="0.1.0"
BUILD_NUMBER="1"
MIN_MACOS="14.0"

# --- Paths --------------------------------------------------------------------
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"

APP_NAME="$EXECUTABLE"                    # bundle directory name on disk
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/${APP_NAME}.app"
PLIST="$APP_DIR/Contents/Info.plist"
BINARY="$APP_DIR/Contents/MacOS/$EXECUTABLE"

echo "▶ Cleaning previous bundle"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"

# Close a previously launched instance so the bundle can be replaced safely.
pkill -x "$EXECUTABLE" 2>/dev/null || true

# --- SwiftPM builds (one pass per architecture) --------------------------------
# NOTE: SwiftPM writes both passes to the same output path (e.g.
# .build/out/Products/Release/bento), so each binary is copied aside right
# after its build pass before the next one overwrites it.
ARCH_DIR="$BUILD_DIR/arch"
mkdir -p "$ARCH_DIR"

echo "▶ Building arm64 (release)"
swift build -c release --arch arm64
BIN_ARM64="$(swift build -c release --arch arm64 --show-bin-path)/$EXECUTABLE"
[ -x "$BIN_ARM64" ] || { echo "ERROR: arm64 binary not found at $BIN_ARM64" >&2; exit 1; }
cp "$BIN_ARM64" "$ARCH_DIR/$EXECUTABLE.arm64"

echo "▶ Building x86_64 (release, cross-compiled)"
swift build -c release --arch x86_64
BIN_X86_64="$(swift build -c release --arch x86_64 --show-bin-path)/$EXECUTABLE"
[ -x "$BIN_X86_64" ] || { echo "ERROR: x86_64 binary not found at $BIN_X86_64" >&2; exit 1; }
cp "$BIN_X86_64" "$ARCH_DIR/$EXECUTABLE.x86_64"

# --- Universal Binary ----------------------------------------------------------
echo "▶ Creating Universal Binary (arm64 + x86_64)"
lipo -create "$ARCH_DIR/$EXECUTABLE.arm64" "$ARCH_DIR/$EXECUTABLE.x86_64" -output "$BINARY"
lipo -info "$BINARY"

case "$(lipo -info "$BINARY" 2>&1)" in
  *arm64*x86_64*|*x86_64*arm64*) : ;;
  *) echo "ERROR: Universal Binary verification failed: $(lipo -info "$BINARY" 2>&1)" >&2; exit 1 ;;
esac

# --- Info.plist ----------------------------------------------------------------
echo "▶ Writing Info.plist"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleDisplayName</key>
	<string>$APP_DISPLAY</string>
	<key>CFBundleExecutable</key>
	<string>$EXECUTABLE</string>
	<key>CFBundleIdentifier</key>
	<string>$BUNDLE_ID</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$APP_DISPLAY</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>CFBundleVersion</key>
	<string>$BUILD_NUMBER</string>
	<key>LSMinimumSystemVersion</key>
	<string>$MIN_MACOS</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
</dict>
</plist>
EOF

plutil -lint "$PLIST"

# --- Ad-hoc code signing ---------------------------------------------------------
echo "▶ Ad-hoc code signing"
codesign --force --strict --sign - "$APP_DIR"
codesign --verify --strict --verbose=1 "$APP_DIR"

# --- Summary -------------------------------------------------------------------
echo ""
echo "✔ Build complete: $APP_DIR"
echo "  $(lipo -info "$BINARY" | sed 's/^.*lipo: input file //I')"
echo "  Bundle ID: $BUNDLE_ID  Version: $VERSION  Min macOS: $MIN_MACOS"
echo ""

if [[ "${1:-}" != "--no-launch" ]]; then
  echo "▶ Launching $APP_NAME.app"
  open "$APP_DIR"
fi
