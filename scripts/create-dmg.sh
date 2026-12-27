#!/usr/bin/env bash
set -euo pipefail

# Packages dist/Otus.app into a styled HiDPI macOS DMG (zero third-party deps).
# Uses native hdiutil + osascript (Finder) + SetFile.
#
# Env overrides:
#   APP_PATH   (default: dist/Otus.app)
#   DMG_PATH   (default: dist/Otus-${VERSION}-arm64.dmg)
#   VERSION    (default: CFBundleShortVersionString in APP_PATH/Contents/Info.plist, else Resources/Info.plist)
#   VOL_NAME   (default: Otus)
#   SKIP_FINDER=1  Skip AppleScript Finder styling (headless fallback only)

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Otus"
DIST_DIR="$ROOT/dist"
APP_PATH="${APP_PATH:-$DIST_DIR/$APP_NAME.app}"
if [[ -z "${VERSION:-}" ]]; then
  if [[ -f "$APP_PATH/Contents/Info.plist" ]]; then
    VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist")"
  else
    VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/Resources/Info.plist")"
  fi
fi
DMG_PATH="${DMG_PATH:-$DIST_DIR/${APP_NAME}-${VERSION}-arm64.dmg}"
VOL_NAME="${VOL_NAME:-$APP_NAME}"
BG_SRC="$ROOT/scripts/dmg/background.tiff"
ICON_SRC="$ROOT/Resources/AppIcon.icns"

# Logical content size matching scripts/dmg/render-background.swift (660x440 @1x, 1320x880 @2x).
WIN_W=660
WIN_H=440
# Finder window bounds include the titlebar height (~28pt on macOS).
TITLEBAR_H=28
WIN_LEFT=260
WIN_TOP=180
WIN_RIGHT=$((WIN_LEFT + WIN_W))
WIN_BOTTOM=$((WIN_TOP + WIN_H + TITLEBAR_H))

ICON_SIZE=112
TEXT_SIZE=13
APP_POS_X=186
APP_POS_Y=212
APPS_POS_X=474
APPS_POS_Y=212

if [[ ! -d "$APP_PATH" ]]; then
  echo "error: missing app bundle at $APP_PATH (run ./scripts/build.sh first)" >&2
  exit 1
fi

if [[ ! -f "$BG_SRC" ]]; then
  echo "Generating missing DMG background at $BG_SRC..."
  swift "$ROOT/scripts/dmg/render-background.swift" "$ROOT/scripts/dmg"
fi

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/otus-dmg-stage.XXXXXX")"
RW_DMG="$(mktemp -u "${TMPDIR:-/tmp}/otus-dmg-rw.XXXXXX").dmg"
MOUNT_DIR=""

cleanup() {
  set +e
  if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
    hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
  fi
  rm -rf "$STAGING_DIR" "$RW_DMG"
}
trap cleanup EXIT

mkdir -p "$(dirname "$DMG_PATH")"
rm -f "$DMG_PATH"

echo "Staging $APP_NAME $VERSION..."
cp -R "$APP_PATH" "$STAGING_DIR/${APP_NAME}.app"
ln -s /Applications "$STAGING_DIR/Applications"

mkdir -p "$STAGING_DIR/.background"
cp "$BG_SRC" "$STAGING_DIR/.background/background.tiff"

# Estimate size generously so HFS+ metadata and Finder .DS_Store always fit.
SIZE_KB="$(du -sk "$STAGING_DIR" | awk '{print $1}')"
IMAGE_MB="$(((SIZE_KB / 1024) + 32))"

echo "Creating temporary read-write image (${IMAGE_MB}m)..."
hdiutil create \
  -srcfolder "$STAGING_DIR" \
  -volname "$VOL_NAME" \
  -fs HFS+ \
  -fsargs "-c c=64,a=16,e=16" \
  -format UDRW \
  -size "${IMAGE_MB}m" \
  "$RW_DMG" >/dev/null

# Attach without auto-opening in Finder yet; parse mounted volume path reliably.
ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
MOUNT_DIR="$(echo "$ATTACH_OUT" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"
if [[ -z "$MOUNT_DIR" || ! -d "$MOUNT_DIR" ]]; then
  echo "error: failed to attach temporary DMG" >&2
  echo "$ATTACH_OUT" >&2
  exit 1
fi
MOUNT_NAME="$(basename "$MOUNT_DIR")"
echo "Mounted at $MOUNT_DIR"

# Hide .background before Finder reads it for the background picture.
chflags hidden "$MOUNT_DIR/.background" || true

# Ensure no stray .fseventsd or Trash clutter if created.
chmod -Rf go-w "$MOUNT_DIR" >/dev/null 2>&1 || true

if [[ "${SKIP_FINDER:-0}" != "1" ]]; then
  echo "Applying Finder layout and HiDPI background..."
  styled=0
  for attempt in 1 2 3; do
    if osascript <<EOF
with timeout of 120 seconds
  tell application "Finder"
    tell disk "$MOUNT_NAME"
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      try
        set pathbar visible of container window to false
      end try
      set the bounds of container window to {$WIN_LEFT, $WIN_TOP, $WIN_RIGHT, $WIN_BOTTOM}

      set viewOptions to the icon view options of container window
      set arrangement of viewOptions to not arranged
      set icon size of viewOptions to $ICON_SIZE
      set text size of viewOptions to $TEXT_SIZE
      set label position of viewOptions to bottom
      set shows item info of viewOptions to false
      set shows icon preview of viewOptions to true
      set background picture of viewOptions to file ".background:background.tiff"

      set position of item "${APP_NAME}.app" of container window to {$APP_POS_X, $APP_POS_Y}
      set position of item "Applications" of container window to {$APPS_POS_X, $APPS_POS_Y}

      try
        set extension hidden of item "${APP_NAME}.app" to true
      end try

      close
      open
      update without registering applications
      delay 2
      -- Re-assert bounds after reopening so Finder flushes exact geometry to .DS_Store.
      set the bounds of container window to {$WIN_LEFT, $WIN_TOP, $WIN_RIGHT, $WIN_BOTTOM}
      set position of item "${APP_NAME}.app" of container window to {$APP_POS_X, $APP_POS_Y}
      set position of item "Applications" of container window to {$APPS_POS_X, $APPS_POS_Y}
      update without registering applications
      delay 2
    end tell
  end tell
end timeout
EOF
    then
      styled=1
      break
    fi
    echo "warning: Finder layout attempt $attempt failed, retrying..." >&2
    sleep 2
  done

  if [[ "$styled" != "1" ]]; then
    echo "error: failed to apply Finder DMG layout after 3 attempts" >&2
    exit 1
  fi

  # Wait briefly for Finder to flush .DS_Store to disk.
  sleep 2
  if [[ ! -f "$MOUNT_DIR/.DS_Store" ]]; then
    echo "warning: .DS_Store was not written before unmount" >&2
  fi
fi

# Close Finder window cleanly before setting the custom volume icon and detaching.
# Applying .VolumeIcon.icns + SetFile -a C after Finder finishes prevents macOS
# from clearing the custom icon attribute during `update without registering applications`.
if [[ "${SKIP_FINDER:-0}" != "1" ]]; then
  osascript -e "tell application \"Finder\" to close window of disk \"$MOUNT_NAME\"" >/dev/null 2>&1 || true
fi

if [[ -f "$ICON_SRC" ]]; then
  cp "$ICON_SRC" "$MOUNT_DIR/.VolumeIcon.icns"
  chflags hidden "$MOUNT_DIR/.VolumeIcon.icns" || true
  if [[ -x /usr/bin/SetFile ]]; then
    /usr/bin/SetFile -a C "$MOUNT_DIR" || true
  fi
fi

# Prevent HFS+ journal/fsevents bloat inside the read-only image.
rm -rf "$MOUNT_DIR/.fseventsd" "$MOUNT_DIR/.Trashes" 2>/dev/null || true
sync

echo "Detaching temporary image..."
for attempt in 1 2 3 4 5; do
  if hdiutil detach "$MOUNT_DIR" >/dev/null 2>&1; then
    MOUNT_DIR=""
    break
  fi
  sleep 2
done
if [[ -n "$MOUNT_DIR" ]]; then
  hdiutil detach "$MOUNT_DIR" -force >/dev/null
  MOUNT_DIR=""
fi

echo "Compressing final DMG (UDZO zlib-level=9)..."
hdiutil convert "$RW_DMG" \
  -format UDZO \
  -imagekey zlib-level=9 \
  -ov \
  -o "$DMG_PATH" >/dev/null

# Verify integrity of final compressed image.
hdiutil verify "$DMG_PATH" >/dev/null

echo "Created $DMG_PATH"
ls -lh "$DMG_PATH"
