#!/usr/bin/env bash
# Uses the explicit signing inputs from TextEngineTool's archive workflow.
set -euo pipefail

script_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repository_directory="$(cd "${script_directory}/.." && pwd)"
: "${SIGN_IDENTITY:?Set SIGN_IDENTITY to your Apple Development or distribution signing identity}"
: "${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to the matching Team ID}"

build_root="${MESS_BUILD_CACHE_ROOT:-${HOME}/Library/Developer/Xcode/DerivedData/MESS-LocalBuilds}/MessUSDZImportKit"
archive_path="${ARCHIVE_PATH:-${build_root}/USDZImportExample.xcarchive}"

xcodebuild \
  -project "${repository_directory}/Examples/USDZImportExample/USDZImportExample.xcodeproj" \
  -scheme USDZImportExample \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "${build_root}/Example" \
  -archivePath "${archive_path}" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="${SIGN_IDENTITY}" \
  DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM}" \
  archive

python3 "${script_directory}/verify-app-bundle.py" \
  "${archive_path}/Products/Applications/USDZImportExample.app" \
  --team "${DEVELOPMENT_TEAM}"
