#!/usr/bin/env bash
set -euo pipefail

version=${1:?Expected the bundle marketing version}
app=${2:?Expected the path to PanBar.app}
image=${3:?Expected the output DMG path}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Expected X.Y.Z' >&2; exit 1; }
[[ -d "$app" && "$image" == *.dmg ]] || { echo 'Invalid app or output path' >&2; exit 1; }
[[ ! -e "$image" ]] || { echo "Refusing to overwrite $image" >&2; exit 1; }

temp=$(mktemp -d "${TMPDIR:-/tmp}/PanBar-dmg.XXXXXXXX")
mount="$temp/mounted"
attached=0
cleanup() {
    if [[ "$attached" == 1 ]]; then
        hdiutil detach "$mount" >/dev/null || return 1
    fi
    rm -rf "$temp"
}
trap cleanup EXIT
trap 'echo "::error::DMG verification failed at line $LINENO" >&2' ERR

mkdir "$temp/staging" "$mount"
ditto "$app" "$temp/staging/PanBar.app"
ln -s /Applications "$temp/staging/Applications"
hdiutil create -quiet -volname "PanBar $version" -fs HFS+ -format UDZO \
    -srcfolder "$temp/staging" "$temp/PanBar.dmg"
hdiutil verify "$temp/PanBar.dmg"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" "$temp/PanBar.dmg"
attached=1
bundle="$mount/PanBar.app"
cmp LICENSE "$bundle/Contents/Resources/LICENSE"
[[ "$(readlink "$mount/Applications")" == /Applications ]]
[[ -x "$bundle/Contents/MacOS/PanBar" ]]
[[ "$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")" == app.panbar.PanBar ]]
[[ "$(plutil -extract CFBundleShortVersionString raw "$bundle/Contents/Info.plist")" == "$version" ]]
[[ "$(plutil -extract PanBarReleaseTag raw "$bundle/Contents/Info.plist")" == "${TAG:-$version}" ]]
codesign --verify --deep --strict --verbose=2 "$bundle"
archs=$(lipo -archs "$bundle/Contents/MacOS/PanBar")
echo "Architectures $archs"
[[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]
if [[ "${REQUIRE_NOTARIZATION:-0}" == 1 ]]; then
    xcrun stapler validate "$bundle"
    spctl --assess --type execute --verbose=2 "$bundle"
fi
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    bash scripts/smoke-package.sh "$bundle" "$temp"
fi
hdiutil detach "$mount"
attached=0
mv "$temp/PanBar.dmg" "$image"
shasum -a 256 "$image"
