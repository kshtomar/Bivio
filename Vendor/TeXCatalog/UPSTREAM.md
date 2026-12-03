# Package catalog

`catalog.json` feeds the Packages window (names, summaries, descriptions, topics, versions, licenses, dependencies and the `.sty`/`.cls` files each package installs).

- Source: TeX Live's package database, `texlive.tlpdb.xz`, from https://mirror.ctan.org/systems/texlive/tlnet/tlpkg/ (TeX Live release 2026), downloaded 2026-12-02. 2.8 MB compressed, 20 MB unpacked.
- Generated with `python3 -I scripts/make_catalog.py texlive.tlpdb Vendor/TeXCatalog/catalog.json`.
- Kept: 3,950 entries of category Package that install at least one `.sty` or `.cls` file, leaving out pre-release (`-dev`) copies of the LaTeX core and dated rollback files such as `array-2016-10-06.sty`. 2,905 of them are offered by the compiler's current package bundle (Tectonic `default_bundle_v33`); the rest (that bundle is TeX Live 2022) are installed from CTAN's TeX Live archive when the user clicks Install.
- Summaries and descriptions come from the TeX Catalogue via TeX Live. Check its terms before distributing the app publicly.

To refresh: download a new `texlive.tlpdb.xz`, unpack it with `xz -d`, rerun the script, then `scripts/build.sh`.
