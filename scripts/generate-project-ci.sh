#!/usr/bin/env bash
# Use the same XcodeGen binary in CI and release builds, independent of Homebrew.
set -euo pipefail
trap 'echo "::error::Project generation failed at line $LINENO" >&2' ERR
version=2.49.1
sha256=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
temp=$(mktemp -d "${RUNNER_TEMP:-/tmp}/panbar-gen.XXXXXXXX")
trap 'rm -rf "$temp"' EXIT
curl -fsSL --retry 3 --max-time 90 \
    "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip" \
    -o "$temp/xcodegen.zip"
echo "$sha256  $temp/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$temp/xcodegen.zip" -d "$temp"
"$temp/xcodegen/bin/xcodegen" generate
