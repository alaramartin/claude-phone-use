#!/bin/zsh
# Builds the app for the iPhone, installs it, launches it and copies the lab
# log back. Usage: scripts/phone.sh [install|log|all]
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE=dev.alara.phoneuse
APP=build/Build/Products/Debug-iphoneos/PhoneUse.app
TEAM=$(security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject | sed -E 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/')
DEVICE=$(xcrun devicectl list devices 2>/dev/null | awk '/iPhone/ && !/unavailable/ {for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F]{8}-/) print $i}' | head -1)

if [[ -z "$DEVICE" ]]; then
  echo "No reachable iPhone. Plug it in, unlock it and tap Trust." >&2
  exit 1
fi

install() {
  xcodegen generate >/dev/null
  xcodebuild -project PhoneUse.xcodeproj -scheme PhoneUse -sdk iphoneos \
    -destination 'generic/platform=iOS' -derivedDataPath build \
    -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM" build | grep -E "error:|BUILD"
  xcrun devicectl device install app --device "$DEVICE" "$APP"
  xcrun devicectl device process launch --device "$DEVICE" --terminate-existing "$BUNDLE"
}

log() {
  mkdir -p build/phone
  xcrun devicectl device copy from --device "$DEVICE" \
    --domain-type appDataContainer --domain-identifier "$BUNDLE" \
    --source Documents/lab.log --destination build/phone/lab.log >/dev/null
  xcrun devicectl device copy from --device "$DEVICE" \
    --domain-type appDataContainer --domain-identifier "$BUNDLE" \
    --source Documents/drops --destination build/phone/drops >/dev/null 2>&1 || true
  echo "build/phone/lab.log ($(wc -l < build/phone/lab.log | tr -d ' ') lines)"
}

case "${1:-all}" in
  install) install ;;
  log) log ;;
  all) install; log ;;
esac
