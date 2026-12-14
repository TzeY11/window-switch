#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Window Switch"
EXECUTABLE_NAME="WindowSwitch"
BUILD_OUT_DIR="$ROOT_DIR/build"
PLIST_PATH="$ROOT_DIR/Resources/Info.plist"

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST_PATH")"
ARCH_LABEL="${RELEASE_ARCH_LABEL:-universal}"
RELEASE_PREFIX="Window-Switch-v${VERSION}-${ARCH_LABEL}"
DMG_PATH="$BUILD_OUT_DIR/${RELEASE_PREFIX}.dmg"
ZIP_PATH="$BUILD_OUT_DIR/${RELEASE_PREFIX}.zip"
CHECKSUM_PATH="$BUILD_OUT_DIR/SHA256SUMS.txt"

# For public open-source distribution without an Apple Developer ID certificate,
# default to ad-hoc signing ("-") rather than a machine-local self-signed cert.
# Staged in a temporary directory so your local dev build/Window Switch.app signature stays intact.
RELEASE_SIGN_IDENTITY="${RELEASE_SIGN_IDENTITY:--}"

BUILD_ARGS=(-c release)
if [[ "$ARCH_LABEL" == "universal" ]]; then
    BUILD_ARGS+=(--arch arm64 --arch x86_64)
else
    BUILD_ARGS+=(--arch "$ARCH_LABEL")
fi

echo "==> Building $EXECUTABLE_NAME (release) for public v${VERSION} (${ARCH_LABEL})..."
cd "$ROOT_DIR"
swift build "${BUILD_ARGS[@]}"

BIN_PATH="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/$EXECUTABLE_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Built executable not found at $BIN_PATH"
    exit 1
fi

echo "==> Built binary architectures:"
lipo -info "$BIN_PATH"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

DMG_ROOT="$STAGE_DIR/dmg-root"
STAGED_APP="$DMG_ROOT/$APP_NAME.app"
mkdir -p "$STAGED_APP/Contents/MacOS"
mkdir -p "$STAGED_APP/Contents/Resources"

cp "$BIN_PATH" "$STAGED_APP/Contents/MacOS/$EXECUTABLE_NAME"
chmod +x "$STAGED_APP/Contents/MacOS/$EXECUTABLE_NAME"
cp "$PLIST_PATH" "$STAGED_APP/Contents/Info.plist"
printf "APPL????" > "$STAGED_APP/Contents/PkgInfo"
"$ROOT_DIR/scripts/compile-icon.sh" "$STAGED_APP/Contents/Resources"

xattr -cr "$STAGED_APP"
echo "==> Signing staged release app with identity: ${RELEASE_SIGN_IDENTITY}"
codesign --force --deep --sign "$RELEASE_SIGN_IDENTITY" "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"

ln -s /Applications "$DMG_ROOT/Applications"

mkdir -p "$BUILD_OUT_DIR"

echo "==> Creating DMG: $DMG_PATH"
rm -f "$DMG_PATH"
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$DMG_ROOT" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null

echo "==> Creating ZIP: $ZIP_PATH"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$STAGED_APP" "$ZIP_PATH"

echo "==> Generating SHA-256 checksums: $CHECKSUM_PATH"
(
    cd "$BUILD_OUT_DIR"
    shasum -a 256 "$(basename "$DMG_PATH")" "$(basename "$ZIP_PATH")" > "$CHECKSUM_PATH"
)

echo "==> Release artifacts ready:"
ls -lh "$DMG_PATH" "$ZIP_PATH" "$CHECKSUM_PATH"
cat "$CHECKSUM_PATH"
