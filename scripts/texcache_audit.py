#!/usr/bin/env python3
"""Checks that a Tectonic cache (Bivio's seed, Contents/Resources/TeXCache) holds the core files
the built-in engine needs, so ordinary documents build offline.

    texcache_audit.py missing CACHE LIST
        Prints the files in LIST (one name per line, # comments) that the cache lacks.
    texcache_audit.py glyphs CACHE
        Prints the glyph and encoding files (.pfb, .otf, .enc) that a font metric (.tfm) in the
        cache needs and the cache lacks, as pdftex.map names them. build.sh fetches both lists,
        so every font the seed can lay out it can also write into the PDF.
    texcache_audit.py verify CACHE LIST
        Exit 1, saying why, unless the cache holds every file in LIST and every glyph file its
        fonts need, and each cached file is the size the bundle index gives (so no download
        stopped part way).
    texcache_audit.py make-list CACHE --tlpdb FILE --catalog FILE > tests/cache-warmup/core-files.txt
        Writes the core list from TeX Live's package database (only on a Mac with TeX Live; the
        list is committed, so builds never need TeX Live). WHOLE and FONTS below say what it holds.
    texcache_audit.py report CACHE --tlpdb FILE --catalog FILE [--list FILE]
        The audit: what the cache lacks from the core, which fonts lack glyphs, and sizes.

The cache's bundle index (bundles/data/<digest>.index: name, offset, length) says what the bundle
offers and how big each file is, so nothing here downloads. Inputs are read as data; nothing in
them runs.
"""
import json
import os
import re
import sys

# The core: TeX Live packages whose run-time files the seed holds whole (minus file types XeTeX
# never reads), and the font families it holds at every standard size.
WHOLE = [
    "latex", "tools", "latexconfig", "l3kernel", "l3packages", "l3backend", "graphics", "graphics-def",
    "graphics-cfg", "amsmath", "amscls", "fontspec", "xunicode", "latex-fonts", "firstaid",
    "jknapltx",  # mathrsfs.sty, for \mathscr in the rsfs fonts below
]
# Font packages: only the files FONT_FILE accepts (sizes 5-25pt; the shapes below; no Cyrillic).
FONTS = ["amsfonts", "cm", "ec", "lm", "rsfs"]
EXTENSIONS = {".sty", ".cls", ".clo", ".def", ".fd", ".cfg", ".dfu", ".ltx", ".tfm", ".pfb", ".otf", ".enc", ".vf"}
# EC/TC (T1 and TS1 Computer Modern) names: family + shape + size (0500 ... 2488). Shapes: roman,
# italic, bold, bold italic, slanted, small caps, typewriter and sans. Each needs a cm-super
# Type 1 file of about 150 KB, so rarer shapes (bold slanted, sans italic, typewriter italic...)
# are left to the Install bar.
EC_SIZES = {"0500", "0600", "0700", "0800", "0900", "1000", "1095", "1200", "1440", "1728", "2074", "2488"}
EC_SHAPES = {"rm", "ti", "bx", "bi", "sl", "cc", "tt", "ss"}
# Latin Modern Type 1 metrics (\usepackage{lmodern}) for T1 (ec-), TS1 (ts1-) and OT1 (rm-) in the
# same shapes, and its math fonts (lmmi, lmsy, lmex, lmbsy, lmmib). Every Latin Modern OpenType
# file comes: they are XeTeX's default text fonts.
LM_TFM = re.compile(r"^(ec-|ts1-|rm-)lm(r|ri|bx|bxi|ro|csc|tt|ss)\d|^lm(mi|sy|ex|bsy|mib)\d")
LM_FD = re.compile(r"^(t1|ts1|ot1|oml|oms|omx)lm")
LM_ENC = {"lm-ec.enc", "lm-ts1.enc", "lm-rm.enc", "lm-mathit.enc", "lm-mathsy.enc", "lm-mathex.enc"}


# Dated copies kept for LaTeX rollback (amsmath-2018-12-01.sty) and pre-release copies.
ROLLBACK = re.compile(r"-\d{4}-\d{2}-\d{2}\.|-dev\.")
# Fonts with no glyphs to write: LaTeX's invisible slide fonts and dummy.tfm.
GLYPHLESS = re.compile(r"^(icm|il)[a-z]+\d+$|^dummy$")


def font_file(package, name):
    stem, ext = os.path.splitext(name)
    if package == "ec":
        m = re.match(r"^(ec|tc)([a-z]{2})(\d{4})$", stem)
        return ext == ".tfm" and bool(m) and m.group(2) in EC_SHAPES and m.group(3) in EC_SIZES
    if package == "lm":
        if ext == ".otf":
            return True
        if ext == ".tfm":
            return bool(LM_TFM.match(stem))
        if ext == ".fd":
            return bool(LM_FD.match(stem))
        if ext == ".enc":
            return name in LM_ENC
        return ext == ".sty"  # lmodern.sty; its .pfb come through glyphs()
    if package == "amsfonts":
        return not stem.startswith("wncy")  # every CM, AMS, Euler and LaTeX symbol font, no Cyrillic
    return True


def bundle_index(cache):
    """name -> size for every file the bundle offers."""
    data = os.path.join(cache, "bundles", "data")
    sizes = {}
    for entry in sorted(os.listdir(data)):
        if entry.endswith(".index"):
            with open(os.path.join(data, entry), encoding="utf-8", errors="replace") as f:
                for line in f:
                    parts = line.split()
                    if len(parts) == 3 and parts[2].isdigit():
                        sizes[parts[0]] = int(parts[2])
    return sizes


def cached(cache):
    """name -> path for every file in the cache's bundle folders."""
    data = os.path.join(cache, "bundles", "data")
    files = {}
    for entry in sorted(os.listdir(data)):
        folder = os.path.join(data, entry)
        if os.path.isdir(folder):
            for name in os.listdir(folder):
                files[name] = os.path.join(folder, name)
    return files


def font_map(path):
    """tfm name -> files its pdftex.map line loads (.pfb/.pfa/.otf/.ttf and .enc)."""
    result = {}
    with open(path, encoding="latin-1") as f:
        for line in f:
            line = line.strip()
            if not line or line[0] in "%#*;":
                continue
            words = re.findall(r'"[^"]*"|\S+', line)
            files = [w.lstrip("<[") for w in words[1:] if w.startswith("<")]
            result[words[0]] = [x for x in files if x]
    return result


def glyphs(cache):
    files = cached(cache)
    offered = bundle_index(cache)
    if "pdftex.map" not in files:
        return [], []
    fmap = font_map(files["pdftex.map"])
    need, unknown = set(), []
    for name in sorted(files):
        if not name.endswith(".tfm"):
            continue
        tfm = name[:-4]
        if tfm in fmap:
            need.update(x for x in fmap[tfm] if x not in files)
        elif tfm + ".vf" not in offered and tfm + ".pfb" not in offered and not GLYPHLESS.match(tfm):
            unknown.append(tfm)  # no map line, no virtual font: xdvipdfmx can't write it
    return sorted(x for x in need if x in offered), unknown


def tlpdb_runfiles(path):
    packages, name, inside = {}, None, False
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("name "):
                name, inside = line[5:], False
                packages[name] = []
            elif line.startswith("runfiles "):
                inside = True
            elif line.startswith(" ") and inside:
                packages[name].append(os.path.basename(line.split()[0]))
            elif not line.startswith(" "):
                inside = False
    return packages


def core_list(cache, tlpdb, catalog):
    offered = bundle_index(cache)
    runfiles = tlpdb_runfiles(tlpdb)
    with open(catalog, encoding="utf-8") as f:
        packages = json.load(f)["packages"]
    want = {}

    def add(package, rule=None):
        for name in runfiles.get(package, []):
            if (os.path.splitext(name)[1] in EXTENSIONS and name in offered and not ROLLBACK.search(name)
                    and (rule is None or rule(package, name))):
                want.setdefault(name, package)

    for package in WHOLE:
        add(package)
    for package in FONTS:
        add(package, font_file)
    # Packages that come with Bivio (any of their .sty/.cls in the seed or the core) come whole,
    # their fonts limited as above. Repeat until nothing new joins.
    present = set(cached(cache))
    while True:
        have = present | set(want)
        bundled = [p["n"] for p in packages if any(f in have for f in p["f"])]
        before = len(want)
        for package in bundled:
            add(package, font_file)
        if len(want) == before:
            return want, bundled


def read_list(path):
    with open(path, encoding="utf-8") as f:
        return [line.split("#")[0].strip() for line in f if line.split("#")[0].strip()]


def mib(n):
    return f"{n / 1048576:.1f} MiB"


def main(argv):
    if len(argv) < 3:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    command, cache = argv[1], argv[2]
    options = dict(zip(argv[3::2], argv[4::2])) if command.startswith(("make-list", "report")) else {}
    if command == "missing":
        files = cached(cache)
        for name in read_list(argv[3]):
            if name not in files:
                print(name)
        return 0
    if command == "glyphs":
        for name in glyphs(cache)[0]:
            print(name)
        return 0
    if command == "verify":
        files, offered = cached(cache), bundle_index(cache)
        listed = read_list(argv[3])
        problems = [f"not in the cache: {n}" for n in listed if n not in files]
        problems += [f"glyphs not in the cache: {n}" for n in glyphs(cache)[0]]
        problems += [f"not the size the bundle gives: {n}" for n in sorted(files)
                     if n in offered and os.path.getsize(files[n]) != offered[n]]
        for line in problems[:20]:
            print(line, file=sys.stderr)
        if len(problems) > 20:
            print(f"... and {len(problems) - 20} more", file=sys.stderr)
        return 1 if problems else 0
    if command == "make-list":
        want, _ = core_list(cache, options["--tlpdb"], options["--catalog"])
        print("# The core files Bivio's seed cache must hold, by TeX Live package. Written by")
        print("# scripts/texcache_audit.py make-list; scripts/build.sh fetches each from Tectonic's bundle.")
        group = None
        for name in sorted(want, key=lambda n: (want[n], n)):
            if want[name] != group:
                group = want[name]
                print(f"# {group}")
            print(name)
        return 0
    if command == "report":
        offered = bundle_index(cache)
        files = cached(cache)
        want, bundled = core_list(cache, options["--tlpdb"], options["--catalog"])
        if "--list" in options:
            want = {n: "list" for n in read_list(options["--list"])}
        missing = sorted(n for n in want if n not in files)
        by_kind = {}
        for n in missing:
            by_kind.setdefault(os.path.splitext(n)[1], []).append(n)
        held = sum(os.path.getsize(p) for p in files.values())
        print(f"cache: {len(files)} files, {mib(held)} in bundle folders")
        print(f"core: {len(want)} files, {mib(sum(offered.get(n, 0) for n in want))}; packages counted as bundled: {len(bundled)}")
        print(f"missing from core: {len(missing)} files, {mib(sum(offered.get(n, 0) for n in missing))}")
        for ext, names in sorted(by_kind.items(), key=lambda kv: -len(kv[1])):
            print(f"  {ext or '(none)'}: {len(names)}  e.g. {', '.join(names[:8])}")
        tfms = [n for n in files if n.endswith(".tfm")]
        need, unknown = glyphs(cache)
        print(f"fonts: {len(tfms)} .tfm cached; glyph/encoding files missing for them: {len(need)} ({mib(sum(offered.get(n, 0) for n in need))})")
        if need:
            print("  " + ", ".join(need[:40]) + (" ..." if len(need) > 40 else ""))
        if unknown:
            print(f"  .tfm with no pdftex.map line and no virtual font: {', '.join(unknown)}")
        return 0
    print(__doc__.strip(), file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
