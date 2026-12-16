"""Pre-generate Russian and Ukrainian vocabulary. See dictionaries/Forms.md."""
import argparse
import ctypes
import gzip
import hashlib
import json
from pathlib import Path
import re
import tempfile
import unicodedata

try:  # Optional for the multi-gigabyte upstream file.
    from isal import igzip as gzip
    import orjson as json
except ImportError:
    pass

DATA = Path(__file__).resolve().parents[1] / "dictionaries"
SHA256 = "5ff2c072f8099f2d2ce484bd6957bf179f046d2ad37bc36555edf8bb84cb5291"
LETTERS = {"ru": "[а-яё]", "uk": "[а-щьюяіїєґ]"}
TOKEN = {code: re.compile(f"{abc}+(?:[-']{abc}+)*") for code, abc in LETTERS.items()}
SLANG = {"slang", "internet-slang", "colloquial", "informal", "neologism"}
TECH = set("""computing programming Internet internet software hardware engineering technology
networking telecommunications electronics sciences natural-sciences mathematics
medicine biology chemistry physics genetics biochemistry biotechnology microbiology
computer-science artificial-intelligence video-games""".split())
BAD = set("""obsolete archaic dated misspelling incorrect nonstandard unattested rare
reconstruction historical alternative romanization transliteration abbreviation initialism
acronym no-gloss nonce-word form-of proper-noun typo dialectal error archaic-spelling""".split())
GRAMMAR = set("""plural singular genitive dative accusative instrumental prepositional locative
vocative imperative past present future participle infinitive comparative superlative
first-person second-person third-person subjunctive conditional feminine masculine neuter""".split())


def clean(value, language):
    value = unicodedata.normalize("NFC", value.replace("\u0301", "").replace("’", "'").replace("ʼ", "'"))
    if 4 <= len(value) <= 96 and TOKEN[language].fullmatch(value):
        return value


def excluded(tags):
    return BAD.intersection(tags) or any(t.startswith("error-") for t in tags)


def spellings(entry):
    code = entry.get("lang_code")
    if code not in TOKEN or entry.get("pos") not in {"noun", "verb", "adj", "adv", "intj"}:
        return
    if excluded(entry.get("tags", [])) or not entry["word"].islower():
        return
    senses = [s for s in entry.get("senses", []) if s.get("glosses") and not excluded(s.get("tags", []))]
    if not senses:
        return
    slang = any(SLANG.intersection(s.get("tags", [])) for s in senses)
    tech = any(TECH.intersection(s.get("topics", [])) for s in senses)
    # A short headword can still provide long inflections, e.g. баг → багах.
    forms = [entry["word"]]
    for form in entry.get("forms", []):
        tags = form.get("tags", [])
        if GRAMMAR.intersection(tags) and not excluded(tags):
            forms.append(form["form"])
    for value in forms:
        word = clean(value, code)
        if word:
            yield word, slang, tech


def extract(source, directory):
    with gzip.open(source, "rb") as rows, (directory / "ru").open("w", encoding="utf-8") as ru, \
            (directory / "uk").open("w", encoding="utf-8") as uk:
        for line in rows:
            # Skip unrelated JSON in the pinned, space-delimited snapshot.
            if b'"lang_code": "ru"' not in line and b'"lang_code": "uk"' not in line:
                continue
            entry = json.loads(line)
            for word, slang, tech in spellings(entry):
                stream = ru if entry["lang_code"] == "ru" else uk
                stream.write(f"{word} {int(slang)} {int(tech)}\n")


def paradigms():
    words = {code: set() for code in TOKEN}
    for line in (DATA / "modern-forms.txt").read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        label, stems, endings = line.split("|")
        code, topic = label.split()
        if code not in TOKEN or topic not in {"tech", "slang"}:
            raise ValueError(label)
        for stem in stems.split():
            for ending in endings.split():
                raw = stem + ("" if ending == "-" else ending)
                word = clean(raw, code)
                if word:
                    words[code].add(word)
                elif len(raw) >= 4:
                    raise ValueError(raw)
    return words


def compile_tables(directory, library, output):
    build = ctypes.CDLL(str(library.resolve())).simba_build_dictionary
    build.argtypes = [ctypes.c_char_p] * 3
    build.restype = ctypes.c_uint64
    output.mkdir(exist_ok=False)
    for code, modern in paradigms().items():
        words, slang, tech = set(), set(), set()
        with (directory / code).open(encoding="utf-8") as entries:
            for entry in entries:
                word, informal, technical = entry.split()
                words.add(word)
                if informal == "1":
                    slang.add(word)
                if technical == "1":
                    tech.add(word)
        if not slang or not tech:
            raise ValueError(f"{code}: missing slang or technical records")
        source = directory / "index.txt"
        source.write_text("".join(w + "\n" for w in sorted(words)), encoding="utf-8")
        count = build(b"words", bytes(source), bytes(output / (code + ".fst")))
        if count != len(words):
            raise ValueError(f"{code}: expected {len(words)} keys, indexed {count}")
        (output / (code + ".txt")).write_text("".join(w + "\n" for w in sorted(modern)), encoding="utf-8")
        print(code, count, "source forms,", len(slang), "slang,", len(tech), "technical,",
              len(modern), "reviewed family forms,", len(words | modern), "distinct")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dump", type=Path)
    parser.add_argument("library", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    with args.dump.open("rb") as f:
        digest = hashlib.file_digest(f, "sha256").hexdigest()
    if digest != SHA256:
        parser.error("Wiktextract snapshot changed. Review sources and update the pin before regenerating.")
    with tempfile.TemporaryDirectory() as temp:
        extract(args.dump, Path(temp))
        compile_tables(Path(temp), args.library, args.output)


if __name__ == "__main__":
    main()
