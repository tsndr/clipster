#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Usage: $(basename "$0") <version> <sha256>" >&2
}

if [[ $# -ne 2 ]]; then
  usage
  exit 1
fi

VERSION="${1#v}"
SHA256="$2"

if ! (LC_ALL=C; [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]); then
  echo "Error: invalid version '$1' (expected X.Y.Z, optional leading v)" >&2
  exit 1
fi

if ! (LC_ALL=C; [[ "$SHA256" =~ ^[0-9a-f]{64}$ ]]); then
  echo "Error: invalid sha256 '$2' (expected 64 lowercase hex characters)" >&2
  exit 1
fi

cat <<EOF
cask "clipster" do
  version "${VERSION}"
  sha256 "${SHA256}"

  url "https://github.com/tsndr/clipster/releases/download/v#{version}/Clipster-#{version}.dmg"
  name "Clipster"
  desc "Lightweight native menu bar clipboard manager with instant search"
  homepage "https://github.com/tsndr/clipster"

  depends_on macos: ">= :sonoma"

  app "Clipster.app"

  uninstall quit: "com.tsndr.clipster"

  zap trash: [
    "~/Library/Application Support/Clipster",
    "~/Library/Caches/com.tsndr.clipster",
    "~/Library/Preferences/com.tsndr.clipster.plist",
  ]
end
EOF
