#!/bin/bash
# Build Simba Switcher for the architecture of this Mac.
set -eu -o pipefail
cd "$(dirname "$0")/.."
signing_identity="${CODE_SIGN_IDENTITY:-}"
if [ -z "$signing_identity" ]; then
    # Use the certificate fingerprint so codesign cannot select another team or
    # a distribution certificate with a similar name.
    if ! signing_identity="$(LC_ALL=C security find-identity -v -p codesigning | awk '
        $2 == "valid" && $3 == "identities" && $4 == "found" { summary = 1 }
        $3 == "\"Apple" && $4 == "Development:" {
            if (length($2) != 40 || $2 !~ /^[[:xdigit:]]+$/) exit 1
            if (!seen[$2]++) print $2
        }
        END { if (!summary) exit 1 }
    ')"; then
        echo "Could not read signing identities. Check your keychain or set CODE_SIGN_IDENTITY explicitly." >&2
        exit 1
    fi
    if [[ "$signing_identity" == *$'\n'* ]]; then
        echo "Multiple Apple Development identities found. Set CODE_SIGN_IDENTITY to the intended certificate fingerprint." >&2
        exit 1
    fi
    signing_identity="${signing_identity:--}"
fi
if [ "$signing_identity" = "-" ]; then
    echo "Using ad hoc signing. macOS may require a fresh Accessibility grant after each update." >&2
fi
if ! command -v cargo >/dev/null && command -v brew >/dev/null; then
    rustup_prefix="$(brew --prefix rustup 2>/dev/null || true)"
    if [ -x "$rustup_prefix/bin/cargo" ]; then export PATH="$rustup_prefix/bin:$PATH"; fi
fi
export MACOSX_DEPLOYMENT_TARGET=13.0
export CARGO_TARGET_DIR="$PWD/target"
sparkle="$(./macos/sparkle.sh)"
cargo rustc --locked --release --lib --features native --crate-type staticlib
out="$PWD/target/macos"
mkdir -p "$out"
stage="$(mktemp -d "$out/.build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Simba Switcher.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
framework="$app/Contents/Frameworks/Sparkle.framework"
ditto "$sparkle/Sparkle.framework" "$framework"
cp "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
cp macos/Info.plist "$app/Contents/Info.plist"
cp macos/Resources/{Dictionaries.json,RustNotices.txt} "$app/Contents/Resources/"
cp dictionaries/Russian-Wiktionary.md "$app/Contents/Resources/"
cp dictionaries/forms/{ru,uk}.fst dictionaries/Forms.md "$app/Contents/Resources/"
cp dictionaries/CATALOG.md "$app/Contents/Resources/Dictionary-Sources.md"
cp -R macos/Resources/*.lproj "$app/Contents/Resources/"
for icon in Simba.icns SimbaIdle.png SimbaPressed.png SimbaMenuIdle.png SimbaMenuPressed.png SimbaMenuSleeping.png SimbaPawPhoto.png; do
    cp "macos/Resources/$icon" "$app/Contents/Resources/$icon"
done
cp integrations/sublime/OTCSwitcher.py "$app/Contents/Resources/OTCSwitcher.py"
awk '/^#/ {print} !/^#/ {exit}' dictionaries/specialty.protect.txt > "$app/Contents/Resources/Dictionary-Notices.txt"
arch="$(uname -m)"
xcrun swiftc -swift-version 5 -Osize -whole-module-optimization \
    -target "$arch-apple-macos13.0" -import-objc-header macos/NativeLexicon.h \
    -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
    macos/*.swift target/release/libotc_switcher.a -Xlinker -dead_strip \
    -o "$app/Contents/MacOS/OTCSwitcher"
strip -x "$app/Contents/MacOS/OTCSwitcher"
# Sign nested executables before the containing framework and app. The
# downloader's own entitlements must not be applied to other executables.
sign=(codesign --force --sign "$signing_identity")
if [[ "$signing_identity" != "-" ]]; then sign+=(--options runtime); fi
case "${CODE_SIGN_TIMESTAMP:-0}" in
    0) sign+=(--timestamp=none) ;;
    1) sign+=(--timestamp) ;;
    *) echo "CODE_SIGN_TIMESTAMP must be 0 or 1." >&2; exit 1 ;;
esac
helpers="$framework/Versions/B"
"${sign[@]}" "$helpers/XPCServices/Installer.xpc"
"${sign[@]}" --preserve-metadata=entitlements "$helpers/XPCServices/Downloader.xpc"
"${sign[@]}" "$helpers/Autoupdate"
"${sign[@]}" "$helpers/Updater.app"
"${sign[@]}" "$framework"
"${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent "$app" "$stage/Simba-Switcher-$arch.zip"
# Replace only these two generated build products, after the new app verifies.
if [ -d "$out/Simba Switcher.app" ]; then mv "$out/Simba Switcher.app" "$stage/previous.app"; fi
if ! mv "$app" "$out/Simba Switcher.app"; then
    if [ -d "$stage/previous.app" ]; then mv "$stage/previous.app" "$out/Simba Switcher.app"; fi
    exit 1
fi
mv -f "$stage/Simba-Switcher-$arch.zip" "$out/Simba-Switcher-$arch.zip"
echo "$out/Simba Switcher.app"
