# Russian and Ukrainian word forms

Simba generates two kinds of vocabulary before packaging. Typing only requires exact local lookups. Each language has its own entries. Capitalization and sentence punctuation follow the existing detector rules.

- The small plain text lists come from Simba's reviewed stems and endings in [modern-forms.txt](modern-forms.txt). These forms can protect the source and verify a correction. For example, the Russian noun family includes `тикетами` and `тикетах`, and the Ukrainian family includes `тікетами` and `тікетах`. Only listed stems take these endings.
- The larger finite-state indexes contain filtered headwords and inflections from published tables. They can prevent changes on the matching source layout. A match here alone cannot select a destination or insert text. The indexes are independent of downloaded dictionaries and personal settings. A damaged or missing index leaves the existing dictionaries operational.

| Language | Table spellings | Slang or informal | Technical or scientific | Reviewed family spellings | Combined unique spellings |
| --- | ---: | ---: | ---: | ---: | ---: |
| Russian | 546,154 | 70,548 | 33,777 | 957 | 546,546 |
| Ukrainian | 308,576 | 25,072 | 15,384 | 491 | 308,947 |

The two topic counts are overlapping subsets of the table spellings. They include inflections of words with at least one qualifying sense. Counts include overlap with other Simba dictionaries. Neither language has complete coverage of new slang, specialized terminology or every inflection.

## Source and attribution

The two .fst files are adaptations of [English Wiktionary contributors' entries](https://en.wiktionary.org/) distributed under [Creative Commons Attribution-ShareAlike 4.0 International](https://creativecommons.org/licenses/by-sa/4.0/). Each entry's revision history identifies its contributors. Retain the attribution, license link and description of changes when redistributing. Share adaptations under the same or a compatible license.

[Kaikki.org](https://kaikki.org/dictionary/rawdata.html) supplied the machine-readable extract via Wiktextract. See Tatu Ylonen, [Wiktextract: Wiktionary as Machine-Readable Structured Data](https://aclanthology.org/2022.lrec-1.140/), LREC 2022.

The builder selects Russian and Ukrainian nouns, verbs, adjectives, adverbs and interjections with usable senses. It excludes names, abbreviations, romanizations and forms marked as obsolete or incorrect, removes acute stress marks, normalizes apostrophes, retains ё and Ukrainian letters, and deduplicates lowercase spellings of 4–96 characters. Existing checks handle shorter words. No definitions, user input or examples are stored.

## Regeneration

Normal builds use the checked-in outputs. To update the tables, obtain the [raw English-edition multilingual JSONL](https://kaikki.org/dictionary/raw-wiktextract-data.jsonl.gz). The December 16, 2026 download had SHA-256 `5ff2c072f8099f2d2ce484bd6957bf179f046d2ad37bc36555edf8bb84cb5291`. The URL rolls forward. Review the data and update the pin and counts for a new snapshot.

Run from the repository root with Python 3.11 or newer and Rust. The optional orjson and isal packages speed up extraction. Use a new output directory.

```sh
cargo rustc --locked --release --lib --features native --crate-type cdylib
python3 dictionaries/builders/build_forms.py raw-wiktextract-data.jsonl.gz target/release/libotc_switcher.dylib target/new-forms
```

Review the counts and generated lists before replacing the four files in dictionaries/forms. Rebuild the app and run the focused layout checks.
