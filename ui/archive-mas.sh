#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Chronoframe"
BUILD_DIR="${SCRIPT_DIR}/build"
ARCHIVE_PATH="${BUILD_DIR}/${APP_NAME}-MAS.xcarchive"
EXPORT_DIR="${BUILD_DIR}/mas-export"
PKG_PATH="${BUILD_DIR}/${APP_NAME}-MAS.pkg"
PROJECT_PATH="${SCRIPT_DIR}/Chronoframe.xcodeproj"
SCHEME_NAME="Chronoframe"
PACKAGING_DIR="${SCRIPT_DIR}/Packaging"
DERIVED_DATA_DIR="${BUILD_DIR}/MASArchiveDerivedData"
EXPORT_OPTIONS_PLIST="${PACKAGING_DIR}/ExportOptions-MAS.plist"
if [ -z "${TMPDIR:-}" ]; then TMPDIR=/tmp; fi
TMP_DIR="${TMPDIR%/}/chronoframe-ui-mas-archive"
MODULE_CACHE_DIR="${TMP_DIR}/module-cache"
SWIFT_HOME_DIR="${TMP_DIR}/home"
SWIFT_CACHE_DIR="${SWIFT_HOME_DIR}/Library/Caches"
VALIDATOR_COMMAND=(
  env
  HOME="$SWIFT_HOME_DIR"
  XDG_CACHE_HOME="$SWIFT_CACHE_DIR"
  CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR"
  SWIFTPM_MODULECACHE_OVERRIDE="$MODULE_CACHE_DIR"
  swift run --disable-sandbox --package-path "$SCRIPT_DIR" ChronoframePackagingTool
)
LOCAL_ARCHIVE=0
ALLOW_PROVISIONING_UPDATES="${CHRONOFRAME_ALLOW_PROVISIONING_UPDATES:-1}"

for arg in "$@"; do
  case "$arg" in
    --local)
      LOCAL_ARCHIVE=1
      ;;
    *)
      echo "error: unknown argument: $arg" >&2
      echo "usage: $0 [--local]" >&2
      exit 64
      ;;
  esac
done

mkdir -p "$BUILD_DIR" "$EXPORT_DIR" "$MODULE_CACHE_DIR" "$SWIFT_CACHE_DIR"
rm -rf "$ARCHIVE_PATH"
rm -rf "$EXPORT_DIR"
rm -rf "$DERIVED_DATA_DIR"
rm -f "$PKG_PATH"

if [ ! -d "$PROJECT_PATH" ]; then
  echo "error: expected Xcode project at $PROJECT_PATH" >&2
  exit 1
fi

if [ ! -f "$EXPORT_OPTIONS_PLIST" ]; then
  echo "error: expected export options at $EXPORT_OPTIONS_PLIST" >&2
  exit 1
fi

echo "📦 Archiving Mac App Store build..."
XCODEBUILD_ARGS=(
  xcodebuild
  -project "$PROJECT_PATH"
  -scheme "$SCHEME_NAME"
  -configuration Release
  -derivedDataPath "$DERIVED_DATA_DIR"
  -archivePath "$ARCHIVE_PATH"
  -destination "generic/platform=macOS"
  CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR"
  SWIFT_MODULECACHE_PATH="$MODULE_CACHE_DIR"
  ENABLE_HARDENED_RUNTIME=YES
  "SWIFT_ACTIVE_COMPILATION_CONDITIONS=MAS_BUILD"
)

if [ "$LOCAL_ARCHIVE" -eq 0 ]; then
  if [ "$ALLOW_PROVISIONING_UPDATES" != "0" ]; then
    XCODEBUILD_ARGS+=(-allowProvisioningUpdates)
  fi
  XCODEBUILD_ARGS+=(
    CODE_SIGN_STYLE=Automatic
  )
else
  XCODEBUILD_ARGS+=(
    CODE_SIGNING_ALLOWED=NO
  )
fi

"${XCODEBUILD_ARGS[@]}" archive >/dev/null

ARCHIVED_APP_PATH="${ARCHIVE_PATH}/Products/Applications/${APP_NAME}.app"
if [ ! -d "$ARCHIVED_APP_PATH" ]; then
  echo "error: expected archived app at $ARCHIVED_APP_PATH" >&2
  exit 1
fi

BACKEND_DIR="${ARCHIVED_APP_PATH}/Contents/Resources/Backend"
if [ -d "$BACKEND_DIR" ]; then
  echo "error: retired backend resources were included in the MAS build" >&2
  exit 1
fi

if [ "$LOCAL_ARCHIVE" -eq 0 ]; then
  echo "📤 Exporting for App Store upload..."
  EXPORT_ARCHIVE_ARGS=(
    xcodebuild
    -exportArchive
    -archivePath "$ARCHIVE_PATH"
    -exportPath "$EXPORT_DIR"
    -exportOptionsPlist "$EXPORT_OPTIONS_PLIST"
  )
  if [ "$ALLOW_PROVISIONING_UPDATES" != "0" ]; then
    EXPORT_ARCHIVE_ARGS+=(-allowProvisioningUpdates)
  fi
  "${EXPORT_ARCHIVE_ARGS[@]}" >/dev/null

  echo "🧾 Validating exported app..."
  PKG_FILE=$(find "$EXPORT_DIR" -maxdepth 1 -name "*.pkg" | head -1)
  EXPORTED_APP="${EXPORT_DIR}/${APP_NAME}.app"
  if [ ! -d "$EXPORTED_APP" ] && [ -n "$PKG_FILE" ]; then
    # An App Store export holds only the .pkg, so check the app inside it.
    EXPANDED_PKG_DIR="${TMP_DIR}/expanded-pkg"
    rm -rf "$EXPANDED_PKG_DIR"
    pkgutil --expand-full "$PKG_FILE" "$EXPANDED_PKG_DIR"
    EXPORTED_APP=$(find "$EXPANDED_PKG_DIR" -maxdepth 4 -type d -name "${APP_NAME}.app" | head -1)
  fi
  if [ -z "$EXPORTED_APP" ] || [ ! -d "$EXPORTED_APP" ]; then
    echo "error: no ${APP_NAME}.app found in $EXPORT_DIR to validate" >&2
    exit 1
  fi
  "${VALIDATOR_COMMAND[@]}" --app-store "$EXPORTED_APP"
  echo "➡️  Version: $(plutil -extract CFBundleShortVersionString raw "$EXPORTED_APP/Contents/Info.plist") ($(plutil -extract CFBundleVersion raw "$EXPORTED_APP/Contents/Info.plist"))"

  if [ -n "$PKG_FILE" ]; then
    cp "$PKG_FILE" "$PKG_PATH"
    echo "✅ Mac App Store archive complete!"
    echo "➡️  Archive bundle: ${ARCHIVE_PATH}"
    echo "➡️  Upload package: ${PKG_PATH}"
    echo ""
    echo "Upload with: xcrun altool --upload-app -f '${PKG_PATH}' -t macos --apiKey YOUR_KEY --apiIssuer YOUR_ISSUER"
    echo "Or use Xcode > Window > Organizer to upload the archive."
  else
    echo "✅ Mac App Store archive complete!"
    echo "➡️  Archive bundle: ${ARCHIVE_PATH}"
    echo "➡️  Export directory: ${EXPORT_DIR}"
    echo ""
    echo "Use Xcode > Window > Organizer to upload the archive."
  fi
else
  echo "🔏 Local MAS archive (unsigned) — validating bundle structure..."
  "${VALIDATOR_COMMAND[@]}" --structure-only "$ARCHIVED_APP_PATH"
  echo "✅ Local Mac App Store archive complete!"
  echo "➡️  Archive bundle: ${ARCHIVE_PATH}"
fi
