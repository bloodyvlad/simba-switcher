#!/usr/bin/env python3
"""Build Simba’s bundled word protection list from pinned public vocabularies."""

import argparse
from datetime import date
import gzip
import hashlib
import http.client
import io
import json
import os
from pathlib import Path
import re
import ssl
import sys
import tempfile
from urllib.request import Request, urlopen


CSPELL_REVISION = "8553042a5d5313a78da1d1b2f181b6fb640260a2"
CSPELL_REPO = "https://raw.githubusercontent.com/streetsidesoftware/cspell-dicts"
# Each heading identifies the expected plain-text format before any rows are read.
CSPELL_FILES = {
    "software-terms/src/software-terms.txt": "# Software Concepts and terms",
    "software-terms/src/coding-terms.txt": "# Coding Related Terms",
    "software-terms/src/software-tools.txt": "# Software tools",
    "en-slang/src/en-slang.txt": "# Modern English slang words",
    "data-science/src/data-science-terms.txt": "# Data Science Related Terms and common methods",
}
# SHA-256 of the MIT permission and warranty paragraphs with normalized whitespace.
# Read the original notices from each revision: these packages have different years.
MIT_BODY_SHA256 = "fe2a9817987f862eaced948f0468c7f51d2fedfc48c5c505b246a49a3870e9a5"
GO_RELEASE = "2026-08-05"
GO_GZ_SHA256 = "86c2e58bd639053cabfafd831afc4049e3da8457cb900879262d164a13ba0273"
TOKEN = re.compile(r"[A-Za-z0-9]+(?:[-'’._][A-Za-z0-9]+)*")


def fetch(url, tls, limit=1024*1024):
    request = Request(url, headers={"User-Agent": "OTC-Switcher/0.1 vocabulary builder"})
    with urlopen(request, context=tls, timeout=30) as response:
        data = response.read(limit + 1)
        expected_size = response.headers.get("Content-Length")
    if not data or len(data) > limit or (expected_size and len(data) != int(expected_size)):
        raise ValueError(f"unexpected download size at {url}")
    return data


def fetch_text(url, tls):
    text = fetch(url, tls).decode("utf-8")
    if any(ord(ch) < 32 and ch not in "\r\n\t" for ch in text):
        raise ValueError(f"unexpected control characters at {url}")
    return text


def cspell_tokens(text, heading):
    lines = text.splitlines()
    if not lines or lines[0] != heading:
        raise ValueError(f"expected word-list heading {heading!r}")
    terms = set()
    for line in lines[1:]:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        # Drop annotations, phrases, CSpell operators, affix rules and nonliteral
        # entries. Never turn a forbidden word or a suggestion into a literal.
        term = re.split(r"\s+#", line, maxsplit=1)[0]
        if TOKEN.fullmatch(term) and any(ch.isalpha() for ch in term):
            terms.add(term.lower())
    if not terms:
        raise ValueError(f"no literal terms under {heading!r}")
    return terms


def go_tokens(compressed):
    limit = 128 * 1024 * 1024
    with gzip.GzipFile(fileobj=io.BytesIO(compressed)) as stream:
        data = stream.read(limit + 1)
    if len(data) > limit:
        raise ValueError("unexpected GO ontology size")
    graph, = json.loads(data)["graphs"]
    if graph["id"] != "http://purl.obolibrary.org/obo/go.owl":
        raise ValueError("unexpected ontology graph")
    terms = set()
    nodes = synonyms = 0
    for node in graph["nodes"]:
        if node["type"] != "CLASS" or not re.fullmatch(r"http://purl.obolibrary.org/obo/GO_[0-9]{7}", node["id"]):
            continue
        meta = node.get("meta", {})
        if meta.get("deprecated"):
            continue
        labels = [node["lbl"]]
        for synonym in meta.get("synonyms", []):
            if synonym["pred"] == "hasExactSynonym":
                labels.append(synonym["val"])
        for label in labels:
            if not isinstance(label, str) or not label.strip():
                raise ValueError("missing active GO term label or synonym")
            terms.update(word.lower() for word in re.findall(r"\b[A-Za-z][A-Za-z0-9]{2,}\b", label))
        nodes += 1
        synonyms += len(labels) - 1
    if not terms or not synonyms:
        raise ValueError("empty GO vocabulary or exact synonym set")
    return terms, nodes, synonyms


def build_pack(revision, go_release, tls):
    header = ["OTC Switcher protection pack", f"CSpell revision: {revision}"]
    terms = set()
    base = f"{CSPELL_REPO}/{revision}/dictionaries"
    packages = sorted({path.split("/")[0] for path in CSPELL_FILES})
    for package in packages:
        license_url = f"{base}/{package}/LICENSE"
        notice = fetch_text(license_url, tls)
        first, marker, remainder = notice.partition("Permission is hereby granted")
        body_hash = hashlib.sha256(" ".join((marker + remainder).split()).encode()).hexdigest()
        if "Copyright" not in first or body_hash != MIT_BODY_SHA256:
            raise ValueError(f"changed license requires review: {license_url}")
        header.extend([f"CSpell {package} license: {license_url}", *notice.rstrip().splitlines()])
    for path, heading in CSPELL_FILES.items():
        url = f"{base}/{path}"
        words = cspell_tokens(fetch_text(url, tls), heading)
        header.append(f"Source: {url} ({len(words)} distinct terms)")
        terms.update(words)
    header.append("CSpell: selected literal single tokens, removed comments, lowercased, deduplicated.")

    go_base = f"https://release.geneontology.org/{go_release}"
    go_url = f"{go_base}/ontology/go-basic.json.gz"
    compressed = fetch(go_url, tls, limit=16*1024*1024)
    checksum = hashlib.sha256(compressed).hexdigest()
    if go_release == GO_RELEASE and checksum != GO_GZ_SHA256:
        raise ValueError("GO ontology differs from the pinned release")
    metadata = json.loads(fetch_text(f"{go_base}/metadata/release-archive-doi.json", tls))
    doi = metadata.get("doi") if isinstance(metadata, dict) else None
    if not isinstance(doi, str) or not re.fullmatch(r"10\.5281/zenodo\.[0-9]+", doi):
        raise ValueError("invalid GO archive DOI")
    words, nodes, synonyms = go_tokens(compressed)
    header.extend([
        f"Source: {go_url} ({len(words)} distinct terms)",
        f"Gene Ontology go-basic, archive {go_release}, https://doi.org/{doi}",
        f"SHA-256 of GO archive input: {checksum}",
        f"Copyright 1999-{go_release[:4]} Gene Ontology Consortium.",
        "CC BY 4.0: https://creativecommons.org/licenses/by/4.0/ (provided without warranty).",
        f"Split {nodes} active GO labels and {synonyms} exact synonyms at punctuation; retained",
        "ASCII alphanumeric tokens of 3+ characters starting with a letter, lowercased and deduplicated.",
        "Attribution: https://geneontology.org/docs/go-citation-policy/",
    ])
    terms.update(words)
    header.extend([f"Distinct protected tokens: {len(terms)}", ""])
    return "".join(f"# {line}\n" if line else "#\n" for line in header) + "\n".join(sorted(terms)) + "\n"


def replace_file(path, content):
    output = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    try:
        with output:
            output.write(content.encode("utf-8"))
        os.replace(output.name, path)
    finally:
        Path(output.name).unlink(missing_ok=True)


def check_versions(revision, go_release, tls):
    url = "https://api.github.com/repos/streetsidesoftware/cspell-dicts/git/ref/heads/main"
    latest = json.loads(fetch_text(url, tls))["object"]["sha"]
    if not re.fullmatch(r"[0-9a-f]{40}", latest):
        raise ValueError("invalid upstream CSpell SHA")
    # GO serves this small release descriptor with unquoted YAML-style keys and values.
    descriptor = fetch_text("https://current.geneontology.org/metadata/release-date.json", tls)
    match = re.fullmatch(r'\s*\{\s*"?date"?\s*:\s*"?(\d{4}-\d{2}-\d{2})"?\s*\}\s*', descriptor)
    if not match:
        raise ValueError("unexpected GO release descriptor")
    latest_go = date.fromisoformat(match[1]).isoformat()
    for name, selected, upstream in [("CSpell", revision, latest), ("GO", go_release, latest_go)]:
        status = "current" if selected == upstream else "differs"
        print(f"{name} {status}: selected {selected}, upstream {upstream}")
    return revision == latest and go_release == latest_go


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--output", type=Path, help="output path for the word protection list")
    mode.add_argument("--check", action="store_true", help="compare selected and published versions without writing a file")
    parser.add_argument("--revision", default=CSPELL_REVISION, help="full CSpell commit SHA")
    parser.add_argument("--go-release", default=GO_RELEASE, help="published GO release date (YYYY-MM-DD)")
    args = parser.parse_args()
    if not re.fullmatch(r"[0-9a-fA-F]{40}", args.revision):
        parser.error("--revision must be a 40-character hexadecimal Git SHA")
    try:
        if date.fromisoformat(args.go_release).isoformat() != args.go_release:
            raise ValueError("expected YYYY-MM-DD for --go-release")
        tls = ssl.create_default_context()
        # Some python.org macOS installs have no bundled trust store.
        if sys.platform == "darwin" and not tls.get_ca_certs() and Path("/etc/ssl/cert.pem").is_file():
            tls.load_verify_locations("/etc/ssl/cert.pem")
        if args.check:
            if not check_versions(args.revision.lower(), args.go_release, tls):
                parser.exit(2)
            return
        pack = build_pack(args.revision.lower(), args.go_release, tls)
        replace_file(args.output, pack)
    except (OSError, ValueError, EOFError, KeyError, TypeError, http.client.HTTPException) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")
    print(f"Wrote {args.output}")


if __name__ == "__main__":
    main()
