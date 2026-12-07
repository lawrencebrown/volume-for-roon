#!/bin/bash
# Make the disk image from a folder holding Volume for Roon.app, with the Finder
# window laid out: background with an arrow, app on the left, Applications on the right.
# Usage: packaging/make-dmg.sh <folder> <output.dmg>
# Finder lays out the window, so the first run asks to let Terminal control Finder.
set -euo pipefail
stage=$1
out=$2
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
mount=""
cleanup() {
    if [[ -n "$mount" ]]; then hdiutil detach -quiet "$mount" 2>/dev/null || true; fi
    rm -rf "$tmp"
}
trap cleanup EXIT

mkdir -p "$stage/.background"
swift "$here/dmg-background.swift" "$tmp"
tiffutil -cathidpicheck "$tmp/background.png" "$tmp/background@2x.png" -out "$stage/.background/background.tiff"
chflags hidden "$stage/.background"
ln -sfn /Applications "$stage/Applications"

hdiutil create -quiet -volname 'Volume for Roon' -srcfolder "$stage" -fs HFS+ -format UDRW -ov "$tmp/rw.dmg"
mount=$(hdiutil attach -readwrite -noverify -noautoopen "$tmp/rw.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}')
disk=$(basename "$mount")

# Icon positions match the arrow in dmg-background.swift. The window is 600×380 inside.
osascript <<OSA
tell application "Finder"
    tell disk "$disk"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set bounds of container window to {200, 120, 800, 528}
        set options to icon view options of container window
        set arrangement of options to not arranged
        set icon size of options to 128
        set text size of options to 13
        set background picture of options to file ".background:background.tiff"
        set position of item "Volume for Roon.app" of container window to {150, 170}
        set position of item "Applications" of container window to {450, 170}
        -- Hidden files are not laid out unless Finder shows them. For people
        -- who show them, keep the folder out of view rather than among the icons.
        set position of item ".background" of container window to {300, 700}
        update without registering applications
        delay 1
        close
    end tell
end tell
OSA

rm -rf "$mount/.fseventsd"
sync
hdiutil detach -quiet "$mount"
mount=""
hdiutil convert -quiet "$tmp/rw.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$out"
