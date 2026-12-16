# Simba Switcher

**[Download Simba Switcher 0.7.10 for Apple silicon](https://github.com/bloodyvlad/simba-switcher/releases/download/v0.7.10/Simba-Switcher-0.7.10-macos-arm64.dmg)** · [All releases](https://github.com/bloodyvlad/simba-switcher/releases)

Requires macOS 13 or later. Open the notarized DMG, drag Simba Switcher to Applications, then launch it and follow the [word replacement setup instructions](macos/README.md#first-run).

**Already using 0.7.0?** Install 0.7.10 once to enable in-app updates. Simba checks GitHub Releases every four hours while running by default. Change automatic checks and opt into silent installation in **Settings → General**. **Check for Updates…** remains available in the menu bar.

Simba Switcher corrects words using your selected macOS keyboard layouts. The menu-bar cat presses its key when the layout changes and curls up when automatic switching is filtered or switching is disabled. Settings contains the app and word lists, layout preferences and login option. The Dock icon appears for Settings and available updates. By default, tap Right Option to cycle the last word or selected text through your enabled layouts. The first tap tries the previous enabled layout, or restores an automatic correction on the last word. See the [macOS setup and test guide](macos/README.md).

**Russian and Ukrainian word forms**. The app includes [offline inflections](dictionaries/Forms.md) for ordinary words, technical terms and slang. For example, `тикетах` stays Russian and `тікетах` stays Ukrainian. No dictionary download is required for these checks. In **Settings → Dictionaries → + Add dictionary**, search for Russian to add RusSpell, [Russian Wiktionary](dictionaries/Russian-Wiktionary.md), or both. Each installs separately and works offline.

**Upgrading your dictionaries**. In Settings → Dictionaries, choose Download for any older pack marked for an abbreviation update. Reimport a custom list from the original file. Older indexes stay usable until the refreshed copy is ready. The built-in [technical abbreviations](dictionaries/shared.initialisms.txt) and [product names](dictionaries/shared.products.txt) work immediately.

The separate Rust command-line prototype replays physical keystrokes with two to five selected layouts. It prints simulated editor text and the layout for the next keystroke. It runs offline and has no external dependencies.

## Run a replay

```sh
cargo run --release -- replay en,es,de,uk,ru en 'ghcr ma;ana  ;'
```

```text
text: "ghcr mañana  ñ"
layout: es
```

The first argument after `replay` chooses the available layouts. The second chooses the starting layout. The last contains physical key positions expressed as US keyboard labels. In the example, the Spanish dictionary recognizes `mañana`, the two spaces survive the edit, and the following semicolon key types `ñ`. Try `'sch;n '` for German or `'ghbdsn hello '` for Ukrainian followed by English.

The reference tables cover US English, Spanish (Spain), German QWERTZ, Ukrainian Enhanced and Russian PC, with base and Shift layers. Space, Tab and newline finish a word. Punctuation inside a token stays available for other layouts to interpret as letters. A trailing unfinished word stays as typed. Dead-key composition, AltGr/Option, Caps Lock and native input-source variants require a platform adapter.

### Where the dictionaries come from

The [macOS app](macos/README.md#dictionaries) uses a built-in vocabulary and downloadable local indexes. See the [language catalog](dictionaries/CATALOG.md) for download links, licensing and gaps. The following instructions cover the separate command-line tools.

The built-in general dictionaries are small, hand-curated sets. An optional builder expands them with frequent spellings checked against a Hunspell dictionary for each language, including its affix rules. A local test pack built from LibreOffice dictionaries and the 2018 FrequencyWords corpus contains 5,000 entries per language. The corpus is a reproducible baseline. Current slang comes from separate sources. [Language dictionaries](https://github.com/LibreOffice/dictionaries) · [Frequency baseline](https://github.com/hermitdave/FrequencyWords/tree/525f9b560de45753a5ea01069454e72e9aa541c6/content/2018)

Add accepted word forms with `--words PATH` before the subcommand. Use one layout code and word per line, separated by a literal tab, in a UTF-8 file. Blank lines and lines starting with `#` are ignored.

```text
de	Zeltlagerprobe
es	otoño
```

The bundled `dictionaries/specialty.protect.txt` contains 16,723 keep-as-typed spellings. They come from CSpell's software, tools, coding, data science and English slang lists, plus the Gene Ontology Consortium’s active biological term names and exact synonyms. The file records revisions, attribution and transformation details. A protected spelling can veto a change. It can trigger a replacement only if an independent selected language dictionary also accepts it. Extra `--protect PATH` files can hold personal terms, identifiers or slang, one token per line, and can be combined with `--words`. [CSpell dictionaries](https://github.com/streetsidesoftware/cspell-dicts) · [Gene Ontology release](https://doi.org/10.5281/zenodo.21844811)

### Keeping packs current

- Run `python3 tools/build_protection_pack.py --check` to compare the bundled CSpell and Gene Ontology pins with upstream. Exit 0 means both match, 2 means a pin differs, and 1 indicates a fetch or data error with valid arguments. To update, set the reviewed versions in the builder and run `python3 tools/build_protection_pack.py --output dictionaries/specialty.protect.txt`. Review the word diff, rerun the detector collision tests and rebuild the binary. Keep personal exceptions in their own file.
- To import slang from all five languages, download a dated English-edition Wiktextract raw JSONL dump. Run `python3 tools/import_slang.py input.jsonl.gz slang.protect.txt --release DUMP_ID`, substituting its actual identifier. Use the result with `--protect slang.protect.txt`. The importer keeps single headwords with an explicitly tagged slang sense. New slang can enter a personal file immediately, even before it appears in published sources. [Wiktionary extraction downloads](https://kaikki.org/dictionary/rawdata.html)
- To generate general word packs, install `spylls==0.1.7` in a build-only Python environment. For example, `python tools/build_common_pack.py --language es /path/to/es_ES /path/to/es-frequencies.txt --limit 5000 --source-note "dictionary and corpus revision IDs" --output common.tsv`. Repeat `--language` for each selected language and use the result with `--words common.tsv`. The dictionary basename refers to a local `.aff` and `.dic` pair. The frequency file contains one word and a positive count per line, in descending count order. Record actual versions and retain each input’s notices when distributing a pack.

The desktop release can check for new packs independently of app updates. The headless prototype loads local data, and the release tools run on demand. A release check should compare false corrections on real technical prose, slang and normal typing as well as the number of terms added. A larger list of replacement candidates can introduce new ambiguities.

## Correction rules

The detector keeps protected identifiers, recognized source words and mixed-case tokens. An uppercase correction requires an exact abbreviation match. For one to 96 physical strokes, it first checks whether the original is a word in the active language. A known spelling in another enabled language can change the input source without editing text. Short physical shortcuts for attested words retain priority. When several destinations yield verified words, replay and interactive sessions choose the most recently used eligible layout. With no matching history, the closest layout in the supplied order wins, preferring the following layout at equal distance. For example, U.S. `njve` renders as `тому` in Russian and Ukrainian. Both are valid destinations.

The simulated editor takes a snapshot of the word, delimiter, field, caret and active layout before checking the word. It replaces that word in a single range edit and sets the new layout only if the snapshot is still current. New input, a caret move, a manual layout change or a focus change invalidates the pending correction. Real editors need separate checks because text replacement and system layout selection are distinct operations there.

### Manual editing and app preferences

The `session` command replays actions from stdin. Left or Right marks the current word as manually edited through the next Space, Tab or newline. Even returning to the same caret position counts. The following fresh word can be corrected normally.

```sh
printf '%s\n' 'keys ghbdtn' left right space 'keys ghbdtn' space |
  cargo run --release -- session en,uk,ru en
```

The final field contains `ghbdtn привет `. Other actions are `toggle`, `pause`, `resume`, `focus APP_ID`, `exclude`, `bind LAYOUT`, `clear` and `show`. Exclude, bind and clear act on the currently focused app. A bound app selects its preferred layout when it next gains focus and skips automatic word correction. Global pause suspends both word corrections and focus-triggered layout changes. Rules live for the simulated session.

In the macOS app, choose Automatic, Manual or Disabled from the menu bar. Automatic can run in all apps, only in whitelisted apps, or in all apps except blacklisted ones. The manual shortcut works in both Automatic and Manual. Choose it in Settings → Hotkey. Enabling a new language in General offers its dictionary when available. Disabled stops the keyboard listener.

## Verification and next milestones

```sh
cargo test --lib
cargo run --release -- bench
```

The benchmark times 16 warmed inputs over 1,000 rounds with all five layouts selected. It reports median, p95 and p99 detector latency. Word-list loading, editor operations, system layout switching and rendering are outside the timer. Use a release build for timings.

1. **macOS editor comparison.** The native adapter has been exercised on an isolated AppKit text view. Compare Simba Switcher, AURA and Switcher3way in TextEdit and a browser input. Type the next key immediately and observe both its glyph and the actual layout. Measure completed, missed and incorrect changes.
2. **Windows editor proof.** Exercise Notepad and a browser input with the same cases. Check whether the control supports a reliable replacement, request the layout for the focused window and verify it actually changed. Leave unsupported controls alone.
3. **Measure before expanding coverage.** Timestamp the boundary key, the completed decision, and the visible correction separately. Use frame capture to detect intermediate erasures. Include rapid typing and cold starts. Validate the proposed 10 ms p99 detector budget with production-sized licensed word lists, then report false corrections and misses on held-out text.
