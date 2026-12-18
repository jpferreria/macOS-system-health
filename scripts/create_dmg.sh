#!/bin/zsh
set -euo pipefail

VERSION="${1:-1.0.0}"
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT_DIR="$PROJECT_DIR/resources"
OUTPUT_DMG="$OUTPUT_DIR/CritMonitor-${VERSION}.dmg"

echo "Building Release CritMonitor.app bundle..."
"$PROJECT_DIR/scripts/build_app_bundle.sh" release

DMG_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/CritMonitor-dmg.XXXXXX")"
trap 'rm -rf "$DMG_STAGE"' EXIT

PAYLOAD_DIR="$DMG_STAGE/payload"
STAGE_DMG="$DMG_STAGE/CritMonitor-${VERSION}.dmg"
mkdir -p "$PAYLOAD_DIR"

cp -R -X "$PROJECT_DIR/CritMonitor.app" "$PAYLOAD_DIR/CritMonitor.app"
codesign --verify --deep --strict "$PAYLOAD_DIR/CritMonitor.app"
ln -s /Applications "$PAYLOAD_DIR/Applications"

echo "Creating compressed DMG ($STAGE_DMG)..."
/usr/bin/hdiutil create \
    -volname "CritMonitor ${VERSION}" \
    -srcfolder "$PAYLOAD_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$STAGE_DMG"

echo "Verifying DMG integrity..."
/usr/bin/hdiutil verify "$STAGE_DMG"

mkdir -p "$OUTPUT_DIR"
cp -f "$STAGE_DMG" "$OUTPUT_DMG"

echo "DMG created successfully:"
ls -lh "$OUTPUT_DMG"
shasum -a 256 "$OUTPUT_DMG"
