#!/bin/bash
# Run a focused macOS adapter check, from a logged-in macOS desktop session.
set -eu -o pipefail
cd "$(dirname "$0")/.."
checks="$PWD/target/macos/checks"
mkdir -p "$checks"
compile=(xcrun swiftc -swift-version 5 -warnings-as-errors -target "$(uname -m)-apple-macos13.0" macos/StrokeSelection.swift macos/Localization.swift)
case "${1:-}" in
    access)
        "${compile[@]}" macos/SwitcherAccess.swift macos/tests/AccessTests.swift -o "$checks/access"
        "$checks/access"
        ;;
    updates)
        shift
        python3 macos/tests/check_updates.py "$@"
        ;;
    editor)
        "${compile[@]}" -D OTC_EDITOR_TESTS macos/SwitcherAccess.swift macos/FocusedEditor.swift macos/tests/EditorTests.swift -o "$checks/editor"
        "$checks/editor"
        ;;
    web)
        "${compile[@]}" macos/SwitcherAccess.swift macos/FocusedEditor.swift macos/tests/WebEditorTests.swift -o "$checks/web"
        "$checks/web"
        ;;
    sublime)
        python3 -B -m unittest discover -s integrations/sublime/tests
        ;;
    exclusions)
        "${compile[@]}" macos/WordOverrides.swift macos/WordExclusions.swift macos/tests/WordExclusionTests.swift -o "$checks/exclusions"
        "$checks/exclusions"
        ;;
    hotkey)
        "${compile[@]}" macos/Hotkey.swift macos/tests/HotkeyTests.swift -o "$checks/hotkey"
        "$checks/hotkey"
        ;;
    controls)
        "${compile[@]}" macos/Hotkey.swift macos/WordPunctuation.swift macos/KeyboardMonitor.swift macos/CorrectionController.swift \
            macos/tests/ControllerTests.swift -o "$checks/controls"
        "$checks/controls"
        ;;
    modes)
        "${compile[@]}" macos/SwitchingPreferences.swift macos/tests/SwitchingPreferencesTests.swift -o "$checks/modes"
        "$checks/modes"
        ;;
    icon)
        app="$PWD/target/macos/Simba Switcher.app"
        if [[ ! -d "$app" ]]; then
            echo "Build the app resources with ./macos/build.sh first." >&2
            exit 1
        fi
        "${compile[@]}" macos/{SwitchingPreferences,LayoutKeycap,MenuIconArtwork,SimbaIconAnimator}.swift macos/tests/IconAnimatorTests.swift -o "$checks/icon"
        "$checks/icon" "$app"
        ;;
    localization)
        app="$PWD/target/macos/Simba Switcher.app"
        "${compile[@]}" macos/tests/LocalizationTests.swift -o "$checks/localization"
        "$checks/localization" "$app"
        ;;
    settings)
        sparkle="$(./macos/sparkle.sh)"
        "${compile[@]}" -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker "$sparkle" macos/AppUpdater.swift \
            -import-objc-header macos/NativeLexicon.h macos/{WordPunctuation,SystemInputOrder,DictionaryStore,NativeLayouts}.swift \
            macos/{SwitcherAccess,SwitchingPreferences,LayoutKeycap,MenuIconArtwork,WordOverrides,Hotkey,HotkeySettings,SimbaSettings,SettingsLists,DictionarySettings}.swift macos/tests/SettingsTests.swift \
            target/release/libotc_switcher.a -o "$checks/settings"
        "$checks/settings"
        ;;
    layouts|dictionaries)
        test_source=macos/tests/LayoutTests.swift
        if [[ "$1" == dictionaries ]]; then test_source=macos/tests/DictionaryTests.swift; fi
        if [[ ! -f target/release/libotc_switcher.a ]]; then
            echo "Build the native Rust archive with ./macos/build.sh first." >&2
            exit 1
        fi
        "${compile[@]}" -import-objc-header macos/NativeLexicon.h macos/{WordPunctuation,SystemInputOrder,DictionaryStore,NativeLayouts}.swift \
            "$test_source" target/release/libotc_switcher.a -o "$checks/$1"
        "$checks/$1"
        ;;
    *)
        echo "Usage: $0 access|editor|web|sublime|exclusions|hotkey|controls|modes|icon|settings|localization|layouts|dictionaries|updates" >&2
        exit 2
        ;;
esac
