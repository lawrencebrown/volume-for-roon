#!/bin/bash
# Write the signed update feed for a release disk image.
#   bash packaging/make-appcast.sh dist/VolumeForRoon-1.7.0.dmg release-notes.md
# Upload the printed appcast.xml to the same GitHub release as the disk image.
# The app reads it from releases/latest, so publishing the release updates everyone.
set -euo pipefail
cd "$(dirname "$0")/.."
image="${1:?Give the release disk image}"
notes="${2:?Give a Markdown file of release notes}"
repo="${APPCAST_REPO:-https://github.com/lawrencebrown/volume-for-roon}"
account="${SPARKLE_ACCOUNT:-volume-for-roon}"
sparkle=$(bash packaging/sparkle.sh)

version=$(plutil -extract CFBundleShortVersionString raw app/Info.plist)
build=$(plutil -extract CFBundleVersion raw app/Info.plist)
minimum=$(plutil -extract LSMinimumSystemVersion raw app/Info.plist)
name=$(basename "$image")
url="${APPCAST_DOWNLOAD_URL:-$repo/releases/download/v$version/$name}"
case "$name" in *"-$version.dmg") ;; *) echo "$name isn't the $version release image" >&2; exit 1 ;; esac
if grep -q ']]>' "$notes"; then echo "Release notes can't contain ]]>" >&2; exit 1; fi

# Prints sparkle:edSignature="…" length="…"
enclosure=$("$sparkle/bin/sign_update" --account "$account" "$image")
feed=dist/appcast.xml
cat > "$feed" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Volume for Roon</title>
    <link>$repo</link>
    <item>
      <title>Version $version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$minimum</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>$repo/releases</sparkle:fullReleaseNotesLink>
      <description sparkle:format="markdown"><![CDATA[
$(cat "$notes")
]]></description>
      <enclosure url="$url" type="application/octet-stream" $enclosure/>
    </item>
  </channel>
</rss>
EOF
xmllint --noout "$feed"
# Sign the feed itself. The app refuses an unsigned or altered feed.
"$sparkle/bin/sign_update" --account "$account" "$feed"
echo "$PWD/$feed"
