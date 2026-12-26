#!/usr/bin/env bash
set -euo pipefail

CONFIG="${1:-release}"
case "${CONFIG}" in
    debug)
        DEFAULT_APP_DIR="build/Debug/Clipster.app"
        ;;
    release)
        DEFAULT_APP_DIR="build/Clipster.app"
        ;;
    *)
        echo "Usage: $0 [debug|release] [output-app-path]" >&2
        exit 1
        ;;
esac

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -n "${2:-}" ]]; then
    if [[ "$2" = /* ]]; then
        APP_DIR="$2"
    else
        APP_DIR="${PWD}/$2"
    fi
else
    APP_DIR="${ROOT_DIR}/${DEFAULT_APP_DIR}"
fi
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
ICON_PATH="${ROOT_DIR}/Sources/ClipsterApp/Resources/AppIcon.icon"
ENTITLEMENTS_PATH="${ROOT_DIR}/Sources/ClipsterApp/Resources/Clipster.entitlements"

cd "${ROOT_DIR}"

SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
BUILD_FLAGS=(
    -Xlinker -platform_version
    -Xlinker macos
    -Xlinker 14.0
    -Xlinker "${SDK_VERSION}"
)

if [[ "${CONFIG}" == "release" && "${CLIPSTER_UNIVERSAL:-1}" == "1" ]]; then
    BUILD_FLAGS+=(--arch arm64 --arch x86_64)
    echo "Building universal Clipster (${CONFIG}, macOS SDK ${SDK_VERSION})..."
else
    echo "Building Clipster (${CONFIG}, macOS SDK ${SDK_VERSION})..."
fi

swift build -c "${CONFIG}" "${BUILD_FLAGS[@]}" ${SWIFT_BUILD_ARGS:-}

BIN_DIR="$(swift build -c "${CONFIG}" --show-bin-path "${BUILD_FLAGS[@]}" ${SWIFT_BUILD_ARGS:-})"
BIN_PATH="${BIN_DIR}/Clipster"

if [[ ! -f "${BIN_PATH}" ]]; then
    echo "Error: expected binary at ${BIN_PATH}" >&2
    exit 1
fi

rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/Clipster"
cp "${ROOT_DIR}/Sources/ClipsterApp/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"
chmod +x "${MACOS_DIR}/Clipster"

# Local builds always disable automatic updates so unsigned/local installs never self-update.
/usr/libexec/PlistBuddy -c "Set :ClipsterAutoUpdateEnabled NO" "${CONTENTS_DIR}/Info.plist"

if [[ -d "${ICON_PATH}" ]]; then
    echo "Compiling app icon..."
    ICON_TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "${ICON_TMP_DIR}"' EXIT
    xcrun actool \
        --compile "${RESOURCES_DIR}" \
        --platform macosx \
        --minimum-deployment-target 14.0 \
        --app-icon AppIcon \
        --output-partial-info-plist "${ICON_TMP_DIR}/partial-info.plist" \
        --output-format human-readable-text \
        --warnings \
        --errors \
        "${ICON_PATH}"
fi

SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
SIGN_ARGS=(--force --deep --sign "${SIGN_IDENTITY}")
if [[ -f "${ENTITLEMENTS_PATH}" ]]; then
    SIGN_ARGS+=(--entitlements "${ENTITLEMENTS_PATH}")
fi

if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "Signing ${APP_DIR} (ad-hoc)..."
else
    echo "Signing ${APP_DIR} with ${SIGN_IDENTITY}..."
fi
codesign "${SIGN_ARGS[@]}" "${APP_DIR}"

echo "Built ${APP_DIR}"
