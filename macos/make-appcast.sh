#!/bin/bash
# Run after stapling. Upload the original DMG and the resulting appcast.xml
# together to the matching stable GitHub release without modifying either file.
set -euo pipefail
export LC_ALL=C

die() { echo "$*" >&2; exit 1; }
read_key() { /usr/bin/plutil -extract "$1" raw -o - "$2"; }
[[ $# == 1 ]] || die "Usage: $0 path/to/Simba-Switcher-X.Y.Z-macos-arm64.dmg"
[[ -f "$1" && ! -L "$1" ]] || die "Expected a regular DMG file."
dir=$(cd "$(dirname "$1")" && pwd -P)
name=$(basename "$1")
dmg="$dir/$name"
root=$(cd "$(dirname "$0")/.." && pwd -P)
plist="$root/macos/Info.plist"
repo=https://github.com/bloodyvlad/simba-switcher
account=com.otcsoft.switcher
version=$(read_key CFBundleShortVersionString "$plist")
build=$(read_key CFBundleVersion "$plist")
minimum=$(read_key LSMinimumSystemVersion "$plist")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $build =~ ^[1-9][0-9]*$ ]] || die "Invalid version or build number."
[[ $minimum =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "Invalid minimum macOS version."
[[ $name == "Simba-Switcher-$version-macos-arm64.dmg" ]] || die "Expected Simba-Switcher-$version-macos-arm64.dmg"
[[ ! -d "$dir/appcast.xml" ]] || die "Expected a file at $dir/appcast.xml."
[[ $(read_key SUFeedURL "$plist") == "$repo/releases/latest/download/appcast.xml" ]] || die "Unexpected update feed URL."
key=$(read_key SUPublicEDKey "$plist")
[[ $key =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "Invalid Sparkle public key."

# Check the actual payload, not a separate app bundle beside the installer.
stage=$(mktemp -d "$dir/.appcast.XXXXXXXX")
mount="$stage/volume"
mounted=false
cleanup() {
    if $mounted; then hdiutil detach "$mount" -quiet || return; fi
    rm -f "$stage/appcast.xml"
    rmdir "$mount" 2>/dev/null || true
    rmdir "$stage"
}
trap cleanup EXIT
original=$(shasum -a 256 "$dmg")
xcrun stapler validate "$dmg"
codesign --verify --strict "$dmg"
mkdir "$mount"
hdiutil attach -readonly -nobrowse -quiet -mountpoint "$mount" "$dmg"
mounted=true
app="$mount/Simba Switcher.app"
[[ -d "$app" && ! -L "$app" ]] || die "Missing Simba Switcher.app in disk image."
codesign --verify --deep --strict -R='identifier "com.otcsoft.switcher" and anchor apple generic and certificate leaf[subject.OU] = "APX2925X66" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
xcrun stapler validate "$app"
lipo -verify_arch arm64 "$app/Contents/MacOS/OTCSwitcher"
for field in CFBundleVersion CFBundleShortVersionString LSMinimumSystemVersion SUPublicEDKey SUFeedURL; do
    actual=$(read_key "$field" "$app/Contents/Info.plist")
    [[ "$actual" == "$(read_key "$field" "$plist")" ]] || die "DMG does not match macos/Info.plist for $field."
done
hdiutil detach "$mount" -quiet
mounted=false

# -p on generate_keys reads an existing public key and cannot provision a new one.
sparkle=$("$root/macos/sparkle.sh")
bin="$sparkle/bin"
public=$("$bin/generate_keys" --account "$account" -p)
[[ "$key" == "$public" ]] || die "The Keychain signing key does not match SUPublicEDKey."
sign=("$bin/sign_update" --account "$account")
signature=$("${sign[@]}" -p "$dmg")
[[ $signature =~ ^[A-Za-z0-9+/]{86}==$ ]] || die "Unexpected signature format."
"${sign[@]}" --verify "$dmg" "$signature"
size=$(stat -f '%z' "$dmg")
date=$(date -u '+%a, %d %b %Y %H:%M:%S +0000')
if [[ $minimum =~ ^[0-9]+\.[0-9]+$ ]]; then minimum="$minimum.0"; fi
feed="$stage/appcast.xml"
cat > "$feed" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Simba Switcher</title>
    <link>$repo/releases</link>
    <description>Stable releases of Simba Switcher for macOS</description>
    <sparkle:bundleIdentifier>$account</sparkle:bundleIdentifier>
    <item>
      <title>Simba Switcher $version</title>
      <pubDate>$date</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$minimum</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <enclosure url="$repo/releases/download/v$version/$name"
                 length="$size" type="application/octet-stream"
                 sparkle:edSignature="$signature"/>
    </item>
  </channel>
</rss>
XML
"${sign[@]}" "$feed"
"${sign[@]}" --verify "$feed"
[[ $(shasum -a 256 "$dmg") == "$original" ]] || die "DMG changed while signing."
mv -f "$feed" "$dir/appcast.xml"
echo "$dir/appcast.xml"
