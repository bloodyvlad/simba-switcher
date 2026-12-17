# Simba Switcher for macOS

Simba Switcher is a local menu-bar app with a Rust word checker, an AppKit menu, and the standard macOS input source selector. Version 0.8.5 supports two to five active layouts. English, Polish, Ukrainian, Russian, French, Brazilian Portuguese, German and Spanish have a small built-in vocabulary. Add a dictionary for broader coverage or to enable automatic checks in an additional language. You can select one enabled macOS input source per language. Automatic mode can switch the system input source for an already-correct word while leaving the text and caret in place.

## First run

1. Move **Simba Switcher.app** into Applications and open it. On first launch, **Settings → General** asks you to choose two to five languages. All layouts start unchecked. Select the ones you want. Choose **Open Keyboard Settings…** to add missing input sources under **Text Input**. Choosing another variant of a language replaces its current variant.
2. Download the dictionaries Simba offers for more words and abbreviations. You can choose **Not Now** and use **Download dictionaries…** in General later. It opens **Add dictionary** with your languages first. Close Settings after choosing at least two languages. If you quit before choosing two, Simba resumes setup on the next launch.
3. Follow the permission prompt if Simba needs access. Choose the button to open System Settings, then enable Simba. Use **+** if the app is missing. The pane is called **Accessibility** on older Macs, **Device Control and Data Access** on macOS 27.0–27.2 and **System & App Protection Override** from 27.3.
   - To use Simba across all apps on macOS 27.3 or later, choose **Override System Protections** when adding Simba. This grants full control of your Mac. The macOS warning describes the scope of the permission. Simba never sends your typing off your Mac or needs access to photos or personal files for corrections. Update checks and dictionary downloads use the internet. [Apple’s permission guide](https://support.apple.com/en-us/149699)
   - For selected apps, choose **Add Apps**. To add more, open **Simba Settings → General → Open System & App Protection Override…**, click **ⓘ** beside Simba Switcher, then **+**. Command-click to select multiple apps. Change **Ask First** to **Always** for each app and authenticate when prompted. Return to an app you allowed. If Simba needs keyboard access, it shows **!** in the menu bar and asks for **Input Monitoring** separately. Click **Open Input Monitoring Settings…** and turn on Simba Switcher. If you dismiss the prompt, click **!** to reopen it. The warning clears when the keyboard listener starts. Reopen Simba if macOS asks.
   - When you switch to a new app, Simba offers setup. Choose **Open System & App Protection Override…**, click **ⓘ** beside Simba Switcher, then use **+** to add the named app if it’s missing. Change **Ask First** to **Always** and click **Done**. **Don’t Ask Again** silences automatic offers for that app. To retry, focus the app and choose **Set up access for…** from the Simba menu.
   - **Microsoft Teams** also uses a separate WebView for its composer. Add the WebView to the same list and set it to **Always**. In the Add dialog press ⇧⌘G and paste the path shown by Simba. For a standard installation it is `/Applications/Microsoft Teams.app/Contents/Helpers/Microsoft Teams WebView.app`. macOS may display it as **Microsoft Teams WebView Helper (Aperitif)**.
   - **Cursor and VS Code** can expose only a fragment of the code editor. In the Simba menu open the current app’s submenu and choose **Set Editor Accessibility Support to On…**. In the editor, set `editor.accessibilitySupport` to `on` to expose the text and caret. This also enables screen reader optimizations.
4. Start in **Manual**, the default. In a new plain-text TextEdit document, select U.S. in the macOS input menu. With only U.S. and Russian enabled in Simba, type `ghbdtn`, then tap and release **Right Option by itself**. The expected result is `привет` and the Russian system layout. Tap again before typing or moving the caret to restore `ghbdtn` and U.S.
5. Choose **Automatic** to try the same example followed by a single Space. The Space stays after the corrected word. With U.S. active, `ghcr ` should stay as typed. With both Russian and Ukrainian selected, U.S. `njve ` becomes `тому ` and the most recently used matching layout becomes active. In **Settings… → Mode**, the Left Arrow option lets you protect the word you are editing through the next Space.

Simba follows the macOS app language. To choose another, open **System Settings → General → Language & Region → Applications**, add **Simba Switcher**, choose the language and relaunch Simba. The interface is available in English, Ukrainian, Russian, Polish, Italian, French, Brazilian Portuguese, German and Spanish. Your typing layouts are configured separately in Simba.

When a word ends in punctuation, Simba checks what the same keys and modifiers produce in the target layout. On Russian – PC, `Пущкпу,` becomes U.S. `George?` because Shift plus the slash key produces a comma on Russian – PC and a question mark on U.S. The U.S. keys `+ma;ana_` produce Spanish `¿mañana?`.

## Hotkey

In **Settings → Hotkey**, choose Right Option (default), Left Option, Shift, Double Shift, or Left Shift + Right Shift. Each choice runs the same manual conversion and undo action. The steps below use the default. A modifier used for normal typing, another shortcut or a click does not trigger a conversion.

Choose **Custom** or **Record shortcut…** and press a function key or a combination with Control or Command. Escape cancels recording. Some common system and editing shortcuts are reserved. Pick a combination you do not already use in other apps. While manual switching is available, Simba consumes the matching custom shortcut so it does not also go to the editor.

**Right Option with text selected** cycles that word, phrase or paragraph through the layouts enabled in Simba. It works in Automatic and Manual modes. The first tap tries the previous enabled layout. Further taps visit the remaining layouts in macOS order and then restore the original. The order is fixed when you start the cycle. Each step uses the original selection. With Russian and Ukrainian – Legacy enabled, the S key maps Russian `ы` to Ukrainian `и` and back. The B key maps Russian `и` to Ukrainian `і` and back. Case is preserved. For example, selected Russian `релиз` becomes Ukrainian `реліз`, and Russian `мы` becomes Ukrainian `ми`. If the active layout cannot type any of the selected letters, Simba uses an enabled layout that covers the selection’s alphabet. When the selected word was written under a different layout, its Cyrillic letters and spelling help identify which keyboard produced it. The manual conversion also works for unfamiliar words. Undo restores the preceding text and input source. When two layouts produce identical text, the layout still advances. Spaces, tabs, line breaks, emoji and characters without a unique mapping are preserved. Mappable punctuation follows its physical key. You can keep tapping even in editors that collapse the selection after replacement, while the confirmed text and caret still match.

**Right Option with no selection** cycles the last word, including after Space. The first tap uses the most recently used other enabled layout. If Simba just corrected the word automatically, that tap restores the original spelling and layout. Further taps follow the macOS layout list from there, skip layouts already visited, and wrap around. The order and original word stay fixed for that cycle. A step can change the system layout even when the spelling looks identical. Trailing spaces stay in place. **Cycle selection or last word** and **Undo last replacement** are also available from the Simba menu. **Last action** reports what happened without displaying the text.

The editor manages ordinary ⌘Z. In a native text view one ordinary undo restored the text. Use Simba’s undo to restore the keyboard layout too.

**Telegram Desktop** supports automatic word correction, selected text conversion, and undo in the message composer. If you grant access per app, add Telegram Desktop separately from Telegram for Mac and choose **Always**.

**Qt apps** can use automatic correction, manual conversion, and undo when their text fields support exact range edits. Tested in the torrent filter in qBittorrent 5.2.3 and in KeePassXC 2.8.0. In KeePassXC, Simba only works in search, entry titles, and notes. It skips passwords, usernames, and unrecognized fields.

**Firefox** exposes web inputs through its application accessibility tree. Simba verifies the selection before typing the correction. After Space, it inserts the corrected word and its trailing space together so the next word starts in the right place. Simba verifies the resulting text and caret before switching the layout.

In the **Microsoft Word for Mac** document body, Simba verifies the intended word or selection before replacing it. For a word followed by Space, Simba preserves the space and checks that the caret is after it. Word manages the replacement’s formatting and proofing language.

**Sublime Text 4** uses a small editor package to read a single selection or the preceding word and replace it as a single native edit. With a Sublime editor window focused, choose **Simba → Sublime Text → Install or update Sublime Text support**. Sublime loads the package from its Packages folder. Update the package once for paired abbreviation corrections. The older bridge still handles single words. Multiple carets, read-only views and open panels are skipped. Remove the `OTCSwitcher` folder under **Preferences → Browse Packages** to uninstall the integration.

## Updates

Simba uses [Sparkle](https://sparkle-project.org/) to check the latest stable GitHub release. In **Settings → General**, **Automatically check for updates** schedules a check every four hours while Simba is running and the Mac is awake. Checks default to on. Choose **Check for Updates…** in the menu bar or in **Settings → About** to check immediately, even if scheduled checks are off.

By default you choose when to install. Sparkle downloads the update, verifies it and offers to relaunch Simba. With automatic checks on, you can select **Automatically install updates in silent mode** in General. Sparkle downloads verified updates in the background and normally applies them when Simba quits. macOS may still ask for permission. Turning automatic checks off clears silent installation. The installer replaces the app bundle and leaves your settings, exclusions and downloaded dictionaries in your user Library.

Update checks request the signed feed from GitHub and follow redirects to GitHub's asset servers. System profiling is off. Update checks do not include keyboard input, dictionary lookups or app lists.

## Modes and app lists

- **Automatic** checks completed words on Space. Choose all apps, only apps on the whitelist, or all apps except those on the blacklist. An empty whitelist allows automatic checks nowhere. An empty blacklist allows them everywhere. Your chosen hotkey still works in every supported editor.
- **Manual** converts text only when you ask. Your chosen hotkey works regardless of either app list.
- **Disabled** pauses switching everywhere, including whitelisted apps. It stops the keyboard listener, cancels pending corrections and suspends on-focus layout changes. Choose Automatic or Manual to resume.

**Automatic in apps** selects the filter. In the tray, open the current app’s name to add it to either list or choose **Preferred layout**. **Keep current** removes the app’s preferred layout. Under **Settings… → Apps**, use the two lists to add or remove apps, and select a preferred-layout entry to edit its layout.

In **Settings… → General**, enable **Show in menu bar** and choose an **Icon style**. The preview shows the resting icon beside the press. Click it to replay. The default, **Big button paw (realistic)**, shows the current layout code (US, PL, РУ or УК, for example). When Simba switches layouts, a cutout of Simba’s photographed paw presses the key and lifts to reveal the new code. **Big button paw (drawn)** and **Big button paw (monochrome)** use illustrated paws. **Long button with paw (monochrome)** shows a wider key. The key dims to 70% opacity in Disabled mode and in apps filtered out of Automatic. **Cat tapping the button** shows the original cat, which curls up when disabled or filtered and taps the key when switching.

If you hide the icon, Simba keeps running. Open Simba Switcher from Applications to return to Settings. Each new Settings window starts on **General** and shows Simba in the Dock until the window closes. An available update can also appear in the Dock until dismissed. **Start at login** controls the macOS login item.

## Dictionaries

**Upgrading from an earlier version**. Older indexes have already lost the original capitalization. In **Settings → Dictionaries**, choose **Download** on a dictionary that offers an abbreviation update. For a manually imported list, import the original file again. Simba keeps the old index available while it checks and prepares the replacement, even if a download fails or you cancel.

When you enable a new language in **Settings → General**, Simba offers its downloadable dictionary if it is missing or needs an abbreviation update. **Not Now** keeps the language enabled. You can install the dictionary later.

In **Settings → Dictionaries**, choose **+ Add dictionary**. Your selected languages appear first. Search for a language and press **Download**. Simba shows download progress, then **Preparing…** while it verifies the file and builds the index. **Ready** shows the number of unique spellings. You can cancel, retry or remove a pack. Removing a downloaded pack leaves the built-in vocabulary, your exclusions and your overrides intact.

Russian and Ukrainian also include [pre-generated word forms](../dictionaries/Forms.md) for ordinary vocabulary, technical terms and slang. They work offline without additional downloads.

For Russian, the main download is Danakt. RusSpell and [Russian Wiktionary](../dictionaries/Russian-Wiktionary.md) are optional supplements for words of at least four letters. You can install or remove either independently. They share the Russian layout and leave the built-in short-word rules in place.

The [catalog with direct downloads, sources and licenses](../dictionaries/CATALOG.md) lists coverage by language and script. For languages without a verified source, choose **Import…** and select a UTF-8 text file with one word per line or a UTF-8 Hunspell `.dic`. Simba reads explicit entries and ignores affix flags. Some packs cover only headwords, nouns or frequent spellings. Review the terms of individual packs before commercial use, particularly Ukrainian VESUM.

Dictionary downloads go directly to the listed provider. Simba checks the expected size and SHA-256 digest, then builds a compact Rust index on a background queue. It stores the finished indexes in `~/Library/Application Support/OTC Switcher/Dictionaries/`. Reopening the app loads them offline. Word checks never send your typing to a server or consult the macOS spellchecker. A language with neither a built-in vocabulary nor a ready dictionary is available for manual cycling only.

## How a word qualifies

Simba checks the physical keys against the selected layouts and verifies the resulting words with the built-in vocabulary and your ready local dictionaries. Excluded words and protected identifiers stay as typed. Automatic mode checks the completed word on Space. In Manual mode, tap Right Option after the word.

Dictionary imports store exact uppercase spellings of two to eight alphabetic letters separately from ordinary words. A spelling such as `ZUS` can verify a Polish correction without making `zus` an ordinary Polish word. Coverage depends on each source. Languages without uppercase letters still use their ordinary vocabulary. Dotted, numeric and mixed-case abbreviations are outside this rule.

The [shared abbreviations](../dictionaries/shared.initialisms.txt) and [product names](../dictionaries/shared.products.txt) work on compatible keyboards. For these terms Simba prefers English when enabled. With Russian and U.S. selected, `ГШ`, `ГЧ` and `вщщдф` can become `UI`, `UX` and `doola`. The English dictionary separately recognizes `doula` from `вщгдф`. Simba does not change one of these spellings into the other.

If the current dictionary also knows the abbreviation, Simba leaves it alone unless the next abbreviation clearly confirms the other layout. With an updated Ukrainian dictionary, `ГШ ЗСУ` stays as typed and `ГШ и ГЧ` can become `UI и UX` in one reversible edit. Simba keeps only the ambiguous abbreviation, its position and at most one supported conjunction in memory for up to eight seconds. Changing focus, navigating or typing unrelated text cancels the pending pair. Both endpoints and the intervening text must still match in the editor.

When several keyboards produce verified corrections, Simba prefers the most recently used eligible layout. For example, U.S. `cdbnxth` can become Russian `свитчер` or Ukrainian – Legacy `світчер`. Either spelling stays on its own layout.

For words of one to 96 characters, Simba first checks the active language. If the original is a word there, Simba keeps it. When another enabled language recognizes the visible spelling, Simba can select its layout without editing the word or delimiter. For example, with the corresponding packs installed, Russian `будемо ` and `цю ` select Ukrainian, and U.S. `robisz ` selects Polish. Broader lists also recognize rare forms. If a spelling occurs in both the source and destination dictionaries, Simba keeps it on the source layout. At one or two letters an established whole-word key conversion can still win, such as U.S. `oj` for Ukrainian `що`. A candidate produced by turning typed letters into a lone initial and punctuation cannot trigger that correction. When multiple other layouts produce verified words, Simba chooses the most recently used matching layout. For example, U.S. `njve` becomes `тому` on both Russian and Ukrainian, while U.S. `b` produces Russian `и` or Ukrainian – Legacy `і`. In either case, the last-used matching layout wins. Simba initializes its history from macOS when available and remembers subsequent layout changes. When no matching layout has been used, Simba prefers the nearest one in the macOS input source list, choosing the following entry at equal distance.

The keyboard listener classifies input events and does not record typed characters. The generic editor adapter reads the relevant range through Accessibility. In a Chromium or Codex composer, the displayed text can include paragraph breaks that the range API omits. For fields up to 16,384 UTF-16 units, Simba can consult the current field value in memory to verify the word and its line boundary. For later paragraphs it verifies that removing display-only paragraph breaks reproduces the editor’s range text before selecting and replacing a word in that paragraph. If the two representations disagree, Simba skips the edit. At a Codex line ending, it verifies the caret against the corrected line’s text node so typing can continue after the space. The Sublime package exchanges the selected range or current word and view information with the app over a private local socket and rechecks the document revision and selection before writing. For a focused Chromium, Electron, or Microsoft Edge WebView2 editor, including the Codex and Teams composers, the app verifies the selection and sends one Unicode text event addressed to that process when macOS can represent the entire replacement. Multiline text travels inside that one event. The app reads back the resulting text and caret before offering switch-back. If a selection cannot fit in one event, it uses a range replacement where the host supports one. Native range edits and the Sublime integration accept one selection up to 65,536 UTF-16 units. The system clipboard stays untouched. Preferences contain mode, layout IDs and app rules, and the last reversible edit lives in memory.

## Your words

In **Settings… → Words**, use the list controls to add, edit or remove exclusions and overrides. An exclusion keeps a spelling as typed. An override specifies the spelling to match, its replacement and the destination keyboard layout. Overrides apply while that layout is selected. For example, to prefer Russian `ну` over English `ye`, choose **Overrides → +**, enter `ye` as typed, enter `ну` as the replacement, and select the Russian layout. Rules match the spelling and case exactly. Exclusions have priority. Right Option cycles the last word or selected text by keyboard position.

With **Automatically add manually fixed words to Exclusions** enabled, use Right Option to choose the spelling you want for a single word. You can also tap Right Option or choose **Undo last replacement** immediately after an unwanted automatic correction, even if Simba changed only the layout. To save the spelling you kept, type the first letter of the next word in the same field, with one space between the words. If you already pressed Space, just start typing the next word. Simba saves the word without surrounding punctuation. You can review or remove it in **Settings… → Words → Exclusions**.

## Coverage of this build

- If system-wide focus points to a window or a text leaf, Simba also checks the frontmost app’s focused editor and its window. It can read a single selection from either macOS range attribute, corroborate missing selected text with a text marker or exact range, and read a bounded single-line field value when range reads are unsupported. Conflicting selections and disjoint ranges cancel the edit.
- The adapter supports writable Accessibility text controls that expose the required range operations. Secure or unsupported fields are skipped. The physical layout mappings use the macOS keyboard tables, including the base and Shift layers. For accented letters Simba can also use unambiguous Option combinations and supported two-key accent sequences. General IME composition is outside this build.
- Automatic mode checks as soon as it sees the first Space after a newly typed word. Clicking into an empty field or starting a fresh word at whitespace is supported. If the editor is still delivering the Space, the controller rechecks at approximately 6, 18, 42 and 90 ms. The first matching observation can complete immediately. A new key or focus change cancels pending work. Native input events, text edits and layout switches are separate operations.
- A local WKWebView integration test verifies multiline replacement, exact switch-back and post-Space editing against the resulting DOM text and caret. It covers ordinary spaces and the nonbreaking space a web composer can use at the end of a line. Web controls that expose the required operations can use a single range replacement and leave the existing delimiter in place.
- AppKit, controller, and Sublime tests cover focus or revision changes, immediate switch-back, chord discrimination, native selection, and protected fields or views. A real host can implement different Accessibility operations. Use the Simba menu’s last-action result to distinguish an unrecognized shortcut, an unreadable selection, a dictionary decision and an unconfirmed edit.

## Build

On macOS with Xcode Command Line Tools and Rust installed, run these commands from the project root.

```sh
./macos/build.sh
open 'target/macos/Simba Switcher.app'
```

The first build downloads the pinned Sparkle distribution, verifies its SHA-256 digest and caches it under `target/sparkle/`. The script builds for the current Mac’s architecture, targets macOS 13 or later, and emits the app and a ZIP in `target/macos/`. For local updates the script uses the single valid Apple Development identity in your keychain. With multiple development identities, set `CODE_SIGN_IDENTITY` explicitly to choose the same signer on each build. With none available, the script warns and builds ad hoc. Each changed ad hoc build can require a fresh grant. Keep the installed app in the same location. Moving from an ad hoc version to a development-signed build can require removing the old Accessibility entry once. [Apple’s guide to code identity across updates](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)

To repeat an individual check after building, run `./macos/test.sh` with one of `access`, `hotkey`, `editor`, `web`, `sublime`, `exclusions`, `controls`, `modes`, `settings`, `localization`, `icon`, `dictionaries`, `updates` or `layouts` in a logged-in desktop session.

## Publishing an update

Each stable GitHub release needs the final signed DMG and its signed `appcast.xml`. Keep the separate Russian Wiktionary download on the 0.7.5 release available for all versions using that catalog entry. Simba follows [the latest release feed](https://github.com/bloodyvlad/simba-switcher/releases/latest/download/appcast.xml). Publishing a newer stable release without that file will break update checks. Keep previews marked as prereleases.

1. Increase the marketing version and the integer build number in `macos/Info.plist`. Sparkle compares the build number. Build on Apple silicon with the release Developer ID identity and `CODE_SIGN_TIMESTAMP=1`. Notarize and staple the app, package it into the signed DMG, then notarize and staple the DMG.
2. On the release Mac, run the commands below with the final DMG path. The signing tool reads the private Ed25519 key from the login Keychain under the account `com.otcsoft.switcher`. Keep a secure backup of that key separately. Only the matching public key belongs in Git. Do not generate a new key for every release.
3. Commit and push the verified source and the matching version tag. Create the release with both files attached. Do not modify the DMG after signing the feed.
4. Run the live probe after publication. It simulates an earlier and current build in disposable app bundles without installing anything.

```sh
version="$(plutil -extract CFBundleShortVersionString raw macos/Info.plist)"
build="$(plutil -extract CFBundleVersion raw macos/Info.plist)"
dir="target/macos/notarized/$version-build$build"
dmg="$dir/Simba-Switcher-$version-macos-arm64.dmg"
./macos/make-appcast.sh "$dmg"
./macos/test.sh updates "$dir/appcast.xml"

# After pushing the matching tag and preparing release notes
gh release create "v$version" "$dmg" "$dir/appcast.xml" --repo bloodyvlad/simba-switcher --verify-tag --latest --notes-file release-notes.md
./macos/test.sh updates --live
```
