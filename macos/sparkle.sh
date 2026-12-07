#!/bin/bash
# Print the absolute framework/tools directory. Keep downloads outside Git.
set -eu -o pipefail
cd "$(dirname "$0")/.."
version=2.10.1
sha256=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
cache="$PWD/target/sparkle"
archive="Sparkle-$version.tar.xz"
root="$cache/$version"
mkdir -p "$cache"
stage="$(mktemp -d "$cache/.fetch.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

file="$cache/$archive"
if [[ ! -f "$file" ]]; then
    file="$stage/$archive"
    curl --fail --location --silent --show-error --retry 2 --proto '=https' \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/$archive" -o "$file"
fi
if [[ "$(shasum -a 256 < "$file" | awk '{print $1}')" != "$sha256" ]]; then
    echo "Invalid checksum for $archive. Remove the cached archive and try again." >&2
    exit 1
fi
if [[ "$file" != "$cache/$archive" ]]; then mv "$file" "$cache/$archive"; fi

if [[ ! -d "$root" ]]; then
    mkdir "$stage/$version"
    tar -xJf "$cache/$archive" -C "$stage/$version" ./bin ./Sparkle.framework ./LICENSE
    mv "$stage/$version" "$root"
fi
codesign --verify --deep --strict "$root/Sparkle.framework"
printf '%s\n' "$root"
