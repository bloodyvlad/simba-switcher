"""Build a --protect pack from the English-edition Wiktextract JSONL dump."""

import argparse
import gzip
import json
import re
import tempfile
import unicodedata
from pathlib import Path


LANGUAGES = {"en", "es", "de", "uk", "ru"}
SLANG = {"slang", "internet-slang"}
EXCLUDED = {
    "archaic", "dated", "incorrect", "misspelling", "no-gloss", "nonce-word",
    "nonstandard", "obsolete", "reconstruction", "romanization", "unattested",
}
TOKEN = re.compile(r"[^\W_]+(?:[-'’][^\W_]+)*")


def slang_word(entry):
    if entry.get("lang_code") not in LANGUAGES or entry.get("pos") in {
        "character", "punct", "romanization", "symbol",
    }:
        return None
    word = unicodedata.normalize("NFC", entry.get("word", ""))
    if not TOKEN.fullmatch(word) or not any(c.isalpha() for c in word):
        return None
    entry_tags = set(entry.get("tags", []))
    for sense in entry.get("senses", []):
        tags = set(sense.get("tags", []))
        combined = entry_tags | tags
        if (sense.get("glosses") and tags & SLANG and not combined & EXCLUDED
                and not any(tag.startswith("error-") for tag in combined)):
            return word
    return None


def import_pack(source, output, release):
    if source.resolve() == output.resolve():
        raise ValueError("input and output must be different files")
    if not release.strip() or not release.isprintable():
        raise ValueError("release identifier must be nonempty and fit on one line")
    words = set()
    opener = gzip.open if source.suffix.lower() == ".gz" else open
    with opener(source, "rt", encoding="utf-8") as stream:
        for number, line in enumerate(stream, 1):
            if not line.strip():
                continue
            try:
                entry = json.loads(line)
                if not isinstance(entry, dict):
                    raise ValueError("expected a Wiktextract JSON object")
                word = slang_word(entry)
            except (ValueError, AttributeError, TypeError) as exc:
                raise ValueError(f"{source}:{number}: {exc}") from exc
            if word is not None:
                words.add(word)

    if not words:
        raise ValueError("no eligible slang terms found; check the input dump and its format")

    # Make a failed read, decompression, or write leave the previous pack intact.
    temp = tempfile.NamedTemporaryFile(
        mode="w", encoding="utf-8", newline="\n", dir=output.parent, delete=False
    )
    try:
        with temp:
            temp.write(
                "# Slang tokens for --protect (en, es, de, uk, ru)\n"
                f"# Input release: {release.strip()}\n"
                "# Wiktionary contributors; extraction by Tatu Ylonen / Kaikki.org.\n"
                "# Source: https://kaikki.org/dictionary/rawdata.html\n"
                "# Original entries and attribution: https://en.wiktionary.org/wiki/<token>\n"
                "# Adaptation: selected single-token headwords with a qualifying slang sense.\n"
                "# CC BY-SA 4.0: https://creativecommons.org/licenses/by-sa/4.0/\n"
            )
            for word in sorted(words):
                temp.write(word + "\n")
        Path(temp.name).replace(output)
    finally:
        Path(temp.name).unlink(missing_ok=True)
    return len(words)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="local raw JSONL file, optionally gzipped")
    parser.add_argument("output", type=Path, help="output path for the --protect dictionary")
    parser.add_argument("--release", required=True, help="source dump date or snapshot identifier")
    args = parser.parse_args()
    try:
        count = import_pack(args.source, args.output, args.release)
    except (OSError, EOFError, ValueError) as exc:
        parser.exit(1, f"{parser.prog}: {exc}\n")
    print(f"Wrote {count} protected tokens to {args.output}")


if __name__ == "__main__":
    main()
