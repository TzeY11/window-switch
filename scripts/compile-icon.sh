#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ICON_SOURCE="$ROOT_DIR/Resources/AppIcon.icon"
PRECOMPILED_DIR="$ROOT_DIR/Resources/CompiledIcon"
OUT_DIR="${1:-$PRECOMPILED_DIR}"

mkdir -p "$OUT_DIR"

if [[ -d "$ICON_SOURCE" ]] && xcrun --find actool >/dev/null 2>&1; then
    TMP_PLIST="$(mktemp)"
    trap 'rm -f "$TMP_PLIST"' EXIT

    xcrun actool "$ICON_SOURCE" \
        --compile "$OUT_DIR" \
        --output-format human-readable-text \
        --notices --warnings --errors \
        --output-partial-info-plist "$TMP_PLIST" \
        --app-icon AppIcon \
        --include-all-app-icons \
        --enable-on-demand-resources NO \
        --development-region en \
        --target-device mac \
        --minimum-deployment-target 14.0 \
        --platform macosx >/dev/null

    if [[ ! -f "$OUT_DIR/Assets.car" || ! -f "$OUT_DIR/AppIcon.icns" ]]; then
        echo "Error: actool succeeded but Assets.car or AppIcon.icns is missing in $OUT_DIR" >&2
        exit 1
    fi
elif [[ -f "$PRECOMPILED_DIR/Assets.car" && -f "$PRECOMPILED_DIR/AppIcon.icns" ]]; then
    # With no output argument the precompiled files are already in place.
    if [[ "$OUT_DIR" -ef "$PRECOMPILED_DIR" ]]; then
        exit 0
    fi
    cp "$PRECOMPILED_DIR/Assets.car" "$OUT_DIR/Assets.car"
    cp "$PRECOMPILED_DIR/AppIcon.icns" "$OUT_DIR/AppIcon.icns"
else
    echo "Warning: actool unavailable and no precompiled icon found in $PRECOMPILED_DIR; skipping app icon." >&2
fi
