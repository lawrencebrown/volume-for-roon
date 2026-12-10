#!/bin/bash
# Download Sparkle once, check its digest, and print the folder it is in.
set -euo pipefail
cd "$(dirname "$0")/.."
version=2.10.1
digest=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
folder="dist/sparkle/$version"
if [[ ! -d "$folder/Sparkle.framework" ]]; then
    mkdir -p dist/sparkle
    archive="dist/sparkle/Sparkle-$version.tar.xz"
    if [[ ! -f "$archive" ]]; then
        curl -fLsS "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$archive.download"
        mv "$archive.download" "$archive"
    fi
    echo "$digest  $archive" | shasum -a 256 -c - >&2
    rm -rf "$folder.partial"
    mkdir -p "$folder.partial"
    tar -xJf "$archive" -C "$folder.partial"
    mv "$folder.partial" "$folder"
fi
echo "$PWD/$folder"
