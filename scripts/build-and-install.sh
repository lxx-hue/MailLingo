#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="${DERIVED_DATA:-/tmp/MailLingoDerivedData}"
LOCAL_XCCONFIG="$ROOT_DIR/Config/Local.xcconfig"

read_xcconfig_var() {
  local key="$1"
  if [[ -f "$LOCAL_XCCONFIG" ]]; then
    grep -E "^[[:space:]]*${key}[[:space:]]*=" "$LOCAL_XCCONFIG" | tail -n 1 | sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]*$//' || true
  fi
}

APP_GROUP_ID="${APP_GROUP_ID:-$(read_xcconfig_var APP_GROUP_ID)}"
if [[ -z "$APP_GROUP_ID" ]]; then
  echo "Error: APP_GROUP_ID is not set." >&2
  echo "Copy Config/Local.xcconfig.example to Config/Local.xcconfig and set DEVELOPMENT_TEAM / APP_GROUP_ID, or pass APP_GROUP_ID=..." >&2
  exit 1
fi

CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "$CODESIGN_IDENTITY" ]]; then
  CODESIGN_IDENTITY="$(security find-identity -v -p codesigning | grep -Eo '"[^"]+"' | head -n 1 | tr -d '"' || true)"
fi
if [[ -z "$CODESIGN_IDENTITY" ]]; then
  echo "Error: No valid codesigning identity found in Keychain." >&2
  echo "Pass CODESIGN_IDENTITY='<SHA-1 or Name>' or install an Apple Development certificate." >&2
  exit 1
fi

echo "Building MailLingo (Release) with APP_GROUP_ID=$APP_GROUP_ID ..."
cd "$ROOT_DIR"
xcodegen generate
xcodebuild -project MailLingo.xcodeproj \
  -scheme MailLingo \
  -configuration Release \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  build

APP_PATH="$DERIVED_DATA/Build/Products/Release/MailLingo.app"
APPEX_PATH="$APP_PATH/Contents/PlugIns/MailLingoExtension.appex"

TMP_ENT_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_ENT_DIR" "$DERIVED_DATA"' EXIT

sed "s|\$(APP_GROUP_ID)|${APP_GROUP_ID}|g" "$ROOT_DIR/MailLingoExtension/MailLingoExtension.entitlements" > "$TMP_ENT_DIR/ext.entitlements"
sed "s|\$(APP_GROUP_ID)|${APP_GROUP_ID}|g" "$ROOT_DIR/MailLingo/MailLingo.entitlements" > "$TMP_ENT_DIR/app.entitlements"

echo "Signing with identity: $CODESIGN_IDENTITY ..."
codesign --force --sign "$CODESIGN_IDENTITY" --options runtime --timestamp=none --entitlements "$TMP_ENT_DIR/ext.entitlements" "$APPEX_PATH"
codesign --force --sign "$CODESIGN_IDENTITY" --options runtime --timestamp=none --entitlements "$TMP_ENT_DIR/app.entitlements" "$APP_PATH"
codesign -vv --deep --strict "$APP_PATH"

echo "Installing to /Applications/MailLingo.app ..."
pkill -x MailLingo || true
pkill -x MailLingoExtension || true
rm -rf /Applications/MailLingo.app
ditto "$APP_PATH" /Applications/MailLingo.app
touch /Applications/MailLingo.app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f -R -trusted /Applications/MailLingo.app

echo "Extension registration status:"
pluginkit -m -v -p com.apple.email.extension | grep -E "maillingo|MailLingo" || true
echo "Done. Enable MailLingo in Apple Mail -> Settings -> Extensions."
