#!/usr/bin/env python3
"""Build an offline --words TSV from ranked word counts and Hunspell dictionaries.

Install spylls==0.1.7 in a separate Python virtual environment to run this tool.
Supply a local basename for each .aff/.dic pair and a UTF-8 frequency list in
descending count order. Record source revisions with --source-note. Each input
has its own license; retain the applicable notices if distributing a pack.
"""

import argparse
import os
import sys
import tempfile
import unicodedata
from pathlib import Path


def common_words(dictionary, code, frequency, limit):
    seen = set()
    last_count = None
    with frequency.open(encoding="utf-8-sig") as rows:
        for number, line in enumerate(rows, 1):
            if not line.strip():
                continue
            fields = line.split()
            if len(fields) != 2 or not fields[1].isascii() or not fields[1].isdecimal():
                raise ValueError(f"{frequency}:{number}: expected word and positive count")
            count = int(fields[1])
            if count < 1 or (last_count is not None and count > last_count):
                raise ValueError(f"{frequency}:{number}: expected descending positive counts")
            last_count = count
            if len(seen) == limit:
                continue

            word = unicodedata.normalize("NFC", fields[0])
            parts = word.replace("’", "'").split("'")
            if (not all(part.isalpha() for part in parts) or sum(map(len, parts)) < 3
                    or any(ch.isupper() for ch in word[1:])):
                continue
            key = word.lower()
            if key in seen:
                continue
            # FrequencyWords lowercases German nouns, while the dictionary
            # generally requires their initial capital. Preserve that evidence.
            if not dictionary.lookup(word):
                if code != "de" or not dictionary.lookup(word.capitalize()):
                    continue
            seen.add(key)
            yield key


def build(args):
    from spylls.hunspell import Dictionary

    seen_codes = set()
    inputs = []
    for code, basename, filename in args.language:
        if code not in {"en", "es", "de", "uk", "ru"} or code in seen_codes:
            raise ValueError(f"unsupported or repeated layout code: {code}")
        seen_codes.add(code)
        for path in (Path(basename + ".aff"), Path(basename + ".dic"), Path(filename)):
            if not path.is_file():
                raise ValueError(f"missing input file: {path}")
            if args.output.resolve() == path.resolve():
                raise ValueError(f"output would overwrite an input: {path}")
        inputs.append((code, basename, Path(filename)))

    temp_path = None
    counts = {}
    try:
        with tempfile.NamedTemporaryFile("w", dir=args.output.parent, encoding="utf-8",
                                         newline="\n", delete=False) as out:
            temp_path = Path(out.name)
            for note in args.source_note:
                for line in note.splitlines():
                    out.write(f"# {line}\n")
            for code, basename, frequency in inputs:
                dictionary = Dictionary.from_files(basename)
                count = 0
                for word in common_words(dictionary, code, frequency, args.limit):
                    out.write(f"{code}\t{word}\n")
                    count += 1
                if not count:
                    raise ValueError(f"{code}: no eligible words in {frequency}")
                counts[code] = count
                del dictionary
        os.replace(temp_path, args.output)
    finally:
        if temp_path is not None:
            temp_path.unlink(missing_ok=True)
    print(", ".join(f"{code}={n}" for code, n in counts.items()), file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--language", nargs=3, action="append", required=True,
                        metavar=("CODE", "HUNSPELL_BASE", "FREQUENCY_FILE"))
    parser.add_argument("--limit", type=int, default=5000, help="maximum accepted words per language")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--source-note", action="append", default=[], help="source revision or attribution")
    args = parser.parse_args()
    if args.limit <= 0:
        parser.error("--limit must be positive")
    try:
        build(args)
    except ModuleNotFoundError as error:
        if error.name != "spylls":
            raise
        parser.exit(1, "Install spylls==0.1.7 in a Python virtual environment for this builder.\n")
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
