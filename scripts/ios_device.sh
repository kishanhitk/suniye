#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_FILE="${ROOT_DIR}/Suniye.xcodeproj"
DERIVED_DATA_PATH="${ROOT_DIR}/.build/ios-device"
CONFIGURATION="Debug"
DEVICE="${SUNIYE_IOS_DEVICE:-}"
TEAM="${SUNIYE_IOS_TEAM:-}"
SHOULD_LAUNCH="0"

usage() {
  cat <<'USAGE'
Usage: scripts/ios_device.sh --device <udid> [Debug|Release] [--launch]

Builds the iOS app and keyboard, signs them for the device, and installs them.
Debug builds are Suniye Preview, which installs next to the App Store app.
Release builds have the IDs of the App Store app.

Options:
  --device <udid>   Target device (or set SUNIYE_IOS_DEVICE)
  --team <id>       Signing team (or set SUNIYE_IOS_TEAM). Default: the team
                    of the first "Apple Development" certificate in the keychain
  --launch          Launch the app after the install
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    Debug|Release) CONFIGURATION="$1" ;;
    --device) DEVICE="${2:?--device needs a value}"; shift ;;
    --team) TEAM="${2:?--team needs a value}"; shift ;;
    --launch) SHOULD_LAUNCH="1" ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [ -z "${DEVICE}" ]; then
  echo "No device. Pass --device <udid> or set SUNIYE_IOS_DEVICE." >&2
  exit 2
fi

if [ -z "${TEAM}" ]; then
  TEAM="$(security find-certificate -c "Apple Development" -p 2>/dev/null \
    | openssl x509 -noout -subject 2>/dev/null \
    | sed -n 's/.*OU *= *\([A-Z0-9]\{10\}\).*/\1/p' | head -1 || true)"
fi
if [ -z "${TEAM}" ]; then
  echo "No signing team. Install an Apple Development certificate or pass --team." >&2
  exit 1
fi

xcodegen generate --spec "${ROOT_DIR}/project.yml"

xcodebuild \
  -project "${PROJECT_FILE}" \
  -scheme SuniyeiOS \
  -configuration "${CONFIGURATION}" \
  -destination "id=${DEVICE}" \
  -derivedDataPath "${DERIVED_DATA_PATH}" \
  -allowProvisioningUpdates \
  -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="${TEAM}" \
  build

APP_PATH="${DERIVED_DATA_PATH}/Build/Products/${CONFIGURATION}-iphoneos/Suniye.app"
xcrun devicectl device install app --device "${DEVICE}" "${APP_PATH}"

if [ "${SHOULD_LAUNCH}" = "1" ]; then
  BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${APP_PATH}/Info.plist")"
  xcrun devicectl device process launch --device "${DEVICE}" --terminate-existing "${BUNDLE_ID}"
fi
