#!/bin/bash
# Downloads the ML Kit resource bundles that the SwiftPM build does not copy
# into the main app bundle, into ./mlkit_bundles where Runner.xcodeproj
# expects them (the "MLKit Bundles" group, Copy Bundle Resources).
#
# The bundles are not committed (see .gitignore); run this once after
# cloning, and again if the ML Kit version changes:
#
#   cd ios && ./download_mlkit_bundles.sh [version]   # default: 9.0.3
#
# Source: d-date/google-mlkit-swiftpm releases, same as the frameworks.

set -e

VERSION="${1:-9.0.3}"
BASE_URL="https://github.com/d-date/google-mlkit-swiftpm/releases/download/${VERSION}"
DEST_DIR="$(cd "$(dirname "$0")" && pwd)/mlkit_bundles"

mkdir -p "${DEST_DIR}"

BUNDLES=(
  "MLKitTranslate_resource.bundle"
)

for bundle in "${BUNDLES[@]}"; do
  echo "Downloading ${bundle} (${VERSION}) ..."
  curl -sL -o "/tmp/${bundle}.zip" "${BASE_URL}/${bundle}.zip"
  unzip -o -q "/tmp/${bundle}.zip" -d "${DEST_DIR}"
done

echo "Done: ${DEST_DIR}"
