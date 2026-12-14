#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
APP_NAME="Window Switch"
EXECUTABLE_NAME="WindowSwitch"
BUILD_OUT_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_OUT_DIR/$APP_NAME.app"

if [[ "$CONFIG" != "debug" && "$CONFIG" != "release" ]]; then
    echo "Usage: $0 [debug|release]"
    exit 1
fi

echo "==> Building $EXECUTABLE_NAME ($CONFIG)..."
cd "$ROOT_DIR"
swift build -c "$CONFIG"

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/$EXECUTABLE_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Built executable not found at $BIN_PATH"
    exit 1
fi

echo "==> Assembling and signing $APP_BUNDLE..."
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
STAGED_APP="$STAGE_DIR/$APP_NAME.app"

mkdir -p "$STAGED_APP/Contents/MacOS"
mkdir -p "$STAGED_APP/Contents/Resources"

cp "$BIN_PATH" "$STAGED_APP/Contents/MacOS/$EXECUTABLE_NAME"
chmod +x "$STAGED_APP/Contents/MacOS/$EXECUTABLE_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$STAGED_APP/Contents/Info.plist"
printf "APPL????" > "$STAGED_APP/Contents/PkgInfo"
"$ROOT_DIR/scripts/compile-icon.sh" "$STAGED_APP/Contents/Resources"

xattr -cr "$STAGED_APP"

SIGN_IDENTITY="${SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    if security find-identity -p codesigning 2>/dev/null | grep -q '"Window Switch Local Dev"'; then
        SIGN_IDENTITY="Window Switch Local Dev"
    else
        FIRST_VALID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/1\)/ {print $2; exit}')"
        SIGN_IDENTITY="${FIRST_VALID:--}"
    fi
fi

echo "    Signing identity: $SIGN_IDENTITY"
codesign --force --deep --sign "$SIGN_IDENTITY" "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"

# Keep the signed bundle outside synced project directories. File providers
# can reattach FinderInfo asynchronously after a successful codesign check.
PROJECT_KEY="$(printf '%s' "$ROOT_DIR" | shasum -a 256 | cut -d' ' -f1)"
LOCAL_BUILD_DIR="$HOME/Library/Application Support/WindowSwitch/Builds/$PROJECT_KEY"
LOCAL_APP="$LOCAL_BUILD_DIR/$APP_NAME.app"
mkdir -p "$LOCAL_BUILD_DIR" "$BUILD_OUT_DIR"
rm -rf "$LOCAL_APP"
mv "$STAGED_APP" "$LOCAL_APP"
codesign --verify --deep --strict "$LOCAL_APP"
rm -rf "$APP_BUNDLE"
ln -s "$LOCAL_APP" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Done! App bundle created at:"
echo "    $APP_BUNDLE"
