#!/usr/bin/env python3
"""Turn TeX Live's package database (texlive.tlpdb) into the compact catalog the
Packages window reads.

Usage: python3 -I scripts/make_catalog.py path/to/texlive.tlpdb Vendor/TeXCatalog/catalog.json

Keeps LaTeX packages and classes only: entries of category Package that install at
least one .sty or .cls file, leaving out pre-release (-dev) copies and dated rollback files. The tlpdb is treated as data; nothing in it is executed.

Each record carries the SHA-512 checksum ("h") and byte size ("z") of the package's
archive in tlnet/archive, from the tlpdb's containerchecksum/containersize. Workbench
refuses any download that doesn't match them, so a CTAN mirror can't substitute files.
Verify the tlpdb itself before running this (see Vendor/TeXCatalog/UPSTREAM.md).
"""
import json
import re
import sys

CHECKSUM = re.compile(r"^[0-9a-f]{128}$")
NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_+-]*$")

# Dated copies kept for LaTeX rollback, e.g. array-2016-10-06.sty; nobody loads them directly.
ROLLBACK = re.compile(r"-\d{4}-\d{2}-\d{2}\.(sty|cls)$")


def entries(path):
    entry, section = {}, None
    with open(path, encoding="utf-8", errors="replace") as handle:
        for raw in handle:
            line = raw.rstrip("\n")
            if not line:
                if entry:
                    yield entry
                entry, section = {}, None
                continue
            if line.startswith(" "):
                if section == "runfiles":
                    entry.setdefault("runfiles", []).append(line.strip().split(" ")[0])
                elif section == "srcfiles":
                    entry.setdefault("srcfiles", []).append(line.strip().split(" ")[0])
                continue
            key, _, value = line.partition(" ")
            section = key if key in ("runfiles", "srcfiles", "docfiles", "binfiles") else None
            if section:
                continue
            if key in ("longdesc", "depend", "catalogue-topics"):
                entry.setdefault(key, []).append(value)
            else:
                entry[key] = value
    if entry:
        yield entry


def basename(path):
    return path.rsplit("/", 1)[-1]


def main(source, target):
    packages = []
    for e in entries(source):
        if e.get("category") != "Package" or "." in e.get("name", "."):
            continue
        # Pre-release copies of the LaTeX core (latex-tools-dev, ...) duplicate the real packages.
        if "pre-release" in " ".join(e.get("catalogue-topics", [])).split() or e["name"].endswith("-dev"):
            continue
        files = sorted({basename(f) for f in e.get("runfiles", []) if f.endswith((".sty", ".cls")) and not ROLLBACK.search(f)})
        if not files:
            continue
        name = e["name"]
        checksum, size = e.get("containerchecksum", ""), e.get("containersize", "")
        if not NAME.match(name) or not CHECKSUM.match(checksum) or not size.isdigit():
            sys.exit(f"{name}: no valid name, containerchecksum or containersize; refusing to write a catalog without them")
        record = {
            "n": name,
            "c": e.get("shortdesc", ""),
            "d": " ".join(e.get("longdesc", [])),
            "t": " ".join(e.get("catalogue-topics", [])).split(),
            "f": files,
            "dep": [d for d in e.get("depend", []) if not d.startswith("collection-") and "." not in d],
            "h": checksum,
            "z": int(size),
        }
        for key, field in (("catalogue-license", "l"), ("catalogue-version", "v"), ("catalogue-ctan", "ctan")):
            if e.get(key):
                record[field] = e[key]
        dtx = sorted({basename(f) for f in e.get("srcfiles", []) if f.endswith(".dtx")})
        if dtx:
            record["dtx"] = dtx
        packages.append(record)
    packages.sort(key=lambda p: p["n"].lower())
    with open(target, "w", encoding="utf-8") as out:
        json.dump({"source": "TeX Live texlive.tlpdb", "packages": packages}, out, ensure_ascii=False, separators=(",", ":"))
    print(f"{len(packages)} packages written to {target}")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
