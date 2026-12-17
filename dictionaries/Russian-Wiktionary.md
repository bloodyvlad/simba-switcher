# Russian Wiktionary supplement

[Download the Russian spelling list for Simba Switcher](https://github.com/bloodyvlad/simba-switcher/releases/download/v0.7.5/Simba-Russian-Wiktionary.txt.gz)

## Attribution and license

The optional spelling list is an adaptation of work by [Russian Wiktionary contributors](https://ru.wiktionary.org/). The source articles and their revision histories identify the individual contributors. The list is distributed under [Creative Commons Attribution-ShareAlike 4.0 International](https://creativecommons.org/licenses/by-sa/4.0/). Keep this credit, the source and license links, and a description of any changes when sharing the list. Distribute adaptations under the same license or a compatible license.

[Kaikki.org](https://kaikki.org/dictionary/rawdata.html) provided the structured data using [Wiktextract](https://github.com/tatuylonen/wiktextract). See Tatu Ylonen, [Wiktextract: Wiktionary as Machine-Readable Structured Data](https://aclanthology.org/2022.lrec-1.140/), LREC 2022.

Simba extracts Russian headwords and inflections, filters out entries tagged as names or abbreviations and senses marked as incorrect or archaic, removes acute stress marks, and retains **ё**. Only lowercase Russian alphabetic forms of 4–96 letters are eligible. Shorter spellings rely on the base dictionary. The result is a sorted, deduplicated UTF-8 word list with one form per line. It contains no definitions or examples. The filter relies on the available lexical tags and cannot resolve every cross-language homograph.

## Build and verification

The [extraction log](https://kaikki.org/dictionary/downloads/ru/ru-extract.log) for this release identified the October 1, 2026 Russian Wiktionary dump, `ruwiktionary-20261001-pages-articles.xml.bz2`, processed October 29. The [compressed JSONL input](https://kaikki.org/dictionary/downloads/ru/ru-extract.jsonl.gz) and log are rolling URLs. Check the input digest before reproducing this snapshot. A newer dump requires new coverage checks, attribution dates and catalog metadata.

Run the [builder](builders/build_russian_wiktionary.py) with Python 3 from the repository root. The release used Python 3.13.4 and zlib 1.2.12. The output path must be new.

```sh
python3 dictionaries/builders/build_russian_wiktionary.py ru-extract.jsonl.gz Simba-Russian-Wiktionary.txt.gz
```

| File | SHA-256 |
| --- | --- |
| Compressed JSONL input | `fdcb978c76b660e0e43977bbf7487c812e6d42e965b0a73e3f5b4ba6981174c4` |
| Compressed spelling list, 7,772,917 bytes | `34025636409ba120f19b9f2fc59f89ed6272b857f415ea379892ec634cc7f122` |
| Plain spelling list, 2,587,692 lines | `ecf0be5e65038bad1b0b4ab767e798fe18631f6c1c9867c79338d44ec59ab7dd` |
