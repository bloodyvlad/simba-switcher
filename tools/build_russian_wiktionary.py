#!/usr/bin/env python3
"""Build a Russian spelling supplement from Kaikki's Russian Wiktionary JSONL.

For attribution, pinned source and build instructions see
dictionaries/Russian-Wiktionary.md. No network access or packages required.
"""

import argparse
import gzip
import hashlib
import json
from pathlib import Path
import re
import unicodedata

# Accept ordinary lower-case words only. Short Russian/Ukrainian homographs
# and case-sensitive initials are left to Simba's base dictionaries.
WORD = re.compile("[а-яё]{4,96}")
EXCLUDED_POS = {
    "abbrev", "affix", "character", "name", "prefix", "root", "suffix",
    "symbol", "unknown",
}
EXCLUDED_TAGS = {
    "abbreviation", "acronym", "archaic", "dated", "error", "incorrect",
    "initialism", "misspelling", "nonstandard-spelling", "obsolete",
    "proper-noun", "typo",
}
EXCLUDED_LABEL = re.compile(r"^(?:устар\.|устаревш|неправ\.|ошиб\.|опечатка)", re.I)
EXCLUDED_CATEGORY = re.compile(
    r"^(?:имена собственные|фамилии|аббревиатуры|ошибки|опечатки|"
    r"устаревшие слова|мужские имена|женские имена)(?:/ru)?$", re.I
)


def excluded(record):
    return not EXCLUDED_TAGS.isdisjoint(record.get("tags", [])) or any(
        EXCLUDED_LABEL.match(label) for label in record.get("raw_tags", [])
    )


def spellings(entry):
    if entry.get("lang_code") != "ru" or entry.get("pos") in EXCLUDED_POS:
        return
    if excluded(entry) or any(
        EXCLUDED_CATEGORY.match(c) for c in entry.get("categories", [])
    ):
        return
    senses = entry.get("senses", [])
    if senses and all(excluded(sense) for sense in senses):
        return
    lemma = entry.get("word", "")
    if not lemma.islower():
        return
    yield lemma
    for form in entry.get("forms", []):
        if not excluded(form):
            yield form["form"]


def build(source, destination):
    words = set()
    with gzip.open(source, "rb") as rows:
        for line in rows:
            for word in spellings(json.loads(line)):
                word = unicodedata.normalize("NFC", word.replace("\u0301", "").strip())
                if WORD.fullmatch(word):
                    words.add(word)
    if not words:
        raise ValueError("No Russian words found")
    # Omit the local filename and timestamp from the gzip header.
    with destination.open("xb") as raw, gzip.GzipFile(
        fileobj=raw, filename="", mode="wb", mtime=0, compresslevel=9
    ) as archive:
        for word in sorted(words):
            archive.write((word + "\n").encode())
    print(f"{len(words)} forms, {destination.stat().st_size} bytes")
    print("SHA-256", hashlib.sha256(destination.read_bytes()).hexdigest())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="ru-extract.jsonl.gz")
    parser.add_argument("destination", type=Path, help="new .txt.gz file")
    args = parser.parse_args()
    build(args.source, args.destination)
