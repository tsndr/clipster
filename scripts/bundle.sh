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

cd "${ROOT_DIR}"

SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
PLATFORM_LINKER_FLAGS=(
    -Xlinker -platform_version
    -Xlinker macos
    -Xlinker 14.0
    -Xlinker "${SDK_VERSION}"
)

echo "Building Clipster (${CONFIG}, macOS SDK ${SDK_VERSION})..."
swift build -c "${CONFIG}" "${PLATFORM_LINKER_FLAGS[@]}" ${SWIFT_BUILD_ARGS:-}

BIN_DIR="$(swift build -c "${CONFIG}" --show-bin-path "${PLATFORM_LINKER_FLAGS[@]}" ${SWIFT_BUILD_ARGS:-})"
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

resolve_signing_identity() {
    if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
        printf '%s\n' "${CODESIGN_IDENTITY}"
        return 0
    fi

    local identities
    identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"

    local match
    match="$(printf '%s\n' "${identities}" | awk -F'"' '
        $2 ~ /^Developer ID Application:/ && dev_id == "" { dev_id = $2 }
        $2 ~ /^Apple Development:/ && apple_dev == "" { apple_dev = $2 }
        END {
            if (dev_id != "") print dev_id
            else if (apple_dev != "") print apple_dev
        }
    ')"

    if [[ -n "${match}" ]]; then
        printf '%s\n' "${match}"
    else
        printf '%s\n' "-"
    fi
}

SIGN_IDENTITY="$(resolve_signing_identity)"
if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "Signing ${APP_DIR} (ad-hoc)..."
else
    echo "Signing ${APP_DIR} with ${SIGN_IDENTITY}..."
fi
codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_DIR}"

echo "Built ${APP_DIR}"
