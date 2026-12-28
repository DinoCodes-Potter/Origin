#!/bin/bash
# Builds Origin.app without Xcode. Needs only Apple's Command Line Tools (about 1 GB):
#   xcode-select --install
# Usage:  ./build.sh          build ./build/Origin.app
#         ./build.sh run      build, then launch it
#         ./build.sh install  build, then copy to /Applications
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Origin"
BUNDLE_ID="${BUNDLE_ID:-io.github.dinocodes-potter.Origin}"   # override: BUNDLE_ID=com.you.Origin ./build.sh
VERSION="2.2.1"
MIN_MACOS="13.0"
OUT="build"
APP="$OUT/$APP_NAME.app"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install the free Command Line Tools first:  xcode-select --install"
  echo "(Then run this script again. Full Xcode is not needed.)"
  exit 1
fi

ARCH="$(uname -m)"            # arm64 or x86_64
rm -rf "$APP" "$OUT/icon.iconset"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Compiling Swift sources ($ARCH)…"
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$APP_NAME" -name '*.swift' | sort)
swiftc -O -parse-as-library \
  -target "$ARCH-apple-macos$MIN_MACOS" \
  -o "$APP/Contents/MacOS/$APP_NAME" \
  "${SOURCES[@]}"

echo "Copying the picture model…"
cp -R "$APP_NAME/Resources/Models" "$APP/Contents/Resources/Models"

echo "Writing Info.plist…"
sed -e "s/\$(DEVELOPMENT_LANGUAGE)/en/" \
    -e "s/\$(EXECUTABLE_NAME)/$APP_NAME/" \
    -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$BUNDLE_ID/" \
    -e "s/\$(PRODUCT_NAME)/$APP_NAME/" \
    -e "s/\$(PRODUCT_BUNDLE_PACKAGE_TYPE)/APPL/" \
    -e "s/\$(MARKETING_VERSION)/$VERSION/" \
    -e "s/\$(CURRENT_PROJECT_VERSION)/91/" \
    -e "s/\$(MACOSX_DEPLOYMENT_TARGET)/$MIN_MACOS/" \
    "$APP_NAME/Resources/Info.plist" > "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"

# With a public key in the repository, the app only installs updates signed by its private half.
if [ -f .github/update-key.pub ]; then
  /usr/libexec/PlistBuddy -c "Add :OriginUpdateKey string $(cat .github/update-key.pub)" "$APP/Contents/Info.plist"
fi

echo "Building icon…"
cp -R "$APP_NAME/Resources/Assets.xcassets/AppIcon.appiconset" "$OUT/icon.iconset"
rm -f "$OUT/icon.iconset/Contents.json"
iconutil -c icns "$OUT/icon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$OUT/icon.iconset"

echo "Signing (ad-hoc, for this Mac)…"
codesign --force --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"

echo "Built $APP"
case "${1:-}" in
  run)     open "$APP" ;;
  install) rm -rf "/Applications/$APP_NAME.app"; cp -R "$APP" /Applications/; open "/Applications/$APP_NAME.app"; echo "Installed to /Applications" ;;
esac
