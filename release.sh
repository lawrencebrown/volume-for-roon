#!/bin/bash
# Build a universal disk image. Set NOTARY_PROFILE to submit it to Apple.
set -euo pipefail
cd "$(dirname "$0")"
identity="${SIGN_IDENTITY:?Set SIGN_IDENTITY to your Developer ID Application identity}"
version=$(plutil -extract CFBundleShortVersionString raw app/Info.plist)
node_version=24.23.0
mkdir -p dist/runtime
work=$(mktemp -d "$PWD/dist/build.XXXXXX")
# Remove the build folder however the script ends.
trap 'rm -rf "$work"' EXIT
stage="$work/image"
app="$stage/Volume for Roon.app"
contents="$app/Contents"
resources="$contents/Resources"
service="$resources/daemon"
mkdir -p "$contents/MacOS" "$contents/Helpers" "$contents/Frameworks" "$service/node_modules"
echo "Build directory $work"
sparkle=$(bash packaging/sparkle.sh)

npm --prefix daemon ci --ignore-scripts
bash check.sh
test "$(node -p "require('./daemon/package.json').version")" = "$version"
cp app/Info.plist "$contents/"
mkdir "$work/RoonVolume.iconset"
swift packaging/icon.swift "$work/RoonVolume.iconset"
iconutil -c icns "$work/RoonVolume.iconset" -o "$resources/RoonVolume.icns"
plutil -insert CFBundleIconFile -string RoonVolume.icns "$contents/Info.plist"
cp app/Resources/{PrivacyInfo.xcprivacy,compact-pause.svg,compact-play.svg,compact-speaker.svg} "$resources/"
cp LICENSE THIRD_PARTY_NOTICES.md "$resources/"
cp daemon/{daemon.js,package.json} "$service/"
cp -R daemon/lib "$service/"
# Include runtime files and licences only. The upstream repositories include development fixtures.
for package in node-roon-api node-roon-api-browse node-roon-api-image node-roon-api-transport node-uuid ws; do
    src="daemon/node_modules/$package"
    dest="$service/node_modules/$package"
    mkdir -p "$dest"
    cp "$src/"*.js "$src/package.json" "$src/"LICENSE* "$dest/"
    if [[ -d "$src/lib" ]]; then cp -R "$src/lib" "$dest/"; fi
done

runtime() {
    local arch=$1 digest=$2 target=$3 archive="dist/runtime/$1.tgz"
    local name="node-v$node_version-darwin-$arch"
    if [[ ! -f "$archive" ]]; then
        curl -fLsS "https://nodejs.org/dist/v$node_version/$name.tar.gz" -o "$work/$arch.download"
        mv "$work/$arch.download" "$archive"
    fi
    echo "$digest  $archive" | shasum -a 256 -c -
    tar -xzf "$archive" -C "$work" "$name/bin/node" "$name/LICENSE"
    cp "$work/$name/LICENSE" "$resources/Node-LICENSE.txt"
    swiftc -O -parse-as-library -target "$target" app/*.swift -o "$work/app-$arch" \
        -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks
}
runtime arm64 fceeebf57c1f4f18aa6aa92114e60e3a55fa8a31210fffac52a2886b24a957c6 arm64-apple-macos13.5
runtime x64 fea7684ed898b204119a840a8283e7062eb61c5a185c1965996d2ebfc36ef666 x86_64-apple-macos13.5
lipo -create "$work"/node-*/bin/node -output "$contents/Helpers/node"
lipo -create "$work"/app-{arm64,x64} -output "$contents/MacOS/RoonVolume"
# Sparkle checks for and installs updates. Its XPC services are only for
# sandboxed apps, so they are left out.
framework="$contents/Frameworks/Sparkle.framework"
ditto "$sparkle/Sparkle.framework" "$framework"
rm -rf "$framework/Versions/B/XPCServices" "$framework/XPCServices"
cp "$sparkle/LICENSE" "$resources/Sparkle-LICENSE.txt"

sign=(codesign --force --options runtime --sign "$identity")
if [[ "$identity" != "-" ]]; then sign+=(--timestamp); fi
"${sign[@]}" --identifier com.lawrencebrown.RoonVolume.node "$contents/Helpers/node"
# Sign Sparkle from the inside out, then the app around it.
"${sign[@]}" "$framework/Versions/B/Autoupdate"
"${sign[@]}" "$framework/Versions/B/Updater.app"
"${sign[@]}" "$framework"
"${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
"$contents/Helpers/node" --jitless packaging/check-helper.cjs "$service"

notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$2"
    xcrun stapler validate "$2"
}

suffix=-review
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    ditto -c -k --keepParent "$app" "$work/app.zip"
    notarize "$work/app.zip" "$app"
    spctl --assess --type execute --verbose "$app"
    suffix=
fi
image="VolumeForRoon-$version$suffix.dmg"
bash packaging/make-dmg.sh "$stage" "$work/$image"
codesign --sign "$identity" "$work/$image"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    notarize "$work/$image" "$work/$image"
    spctl --assess --type open --context context:primary-signature --verbose "$work/$image"
fi
hdiutil verify -quiet "$work/$image"
mv "$work/$image" "dist/$image"
rm -rf "$work"
shasum -a 256 "dist/$image"
