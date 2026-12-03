# Package catalog

`catalog.json` feeds the Packages window (names, summaries, descriptions, topics, versions, licenses, dependencies and the `.sty`/`.cls` files each package installs).

- Source: TeX Live's package database, `texlive.tlpdb.xz`, from https://mirror.ctan.org/systems/texlive/tlnet/tlpkg/ (TeX Live release 2026), signed by TeX Live on 2026-12-02 and verified (see `SOURCE.json`). 2.8 MB compressed, 20 MB unpacked.
- Generated with `python3 -I scripts/make_catalog.py texlive.tlpdb Vendor/TeXCatalog/catalog.json`.
- Kept: 3,950 entries of category Package that install at least one `.sty` or `.cls` file, leaving out pre-release (`-dev`) copies of the LaTeX core and dated rollback files such as `array-2016-10-06.sty`. 2,905 of them are offered by the compiler's current package bundle (Tectonic `default_bundle_v33`); the rest (that bundle is TeX Live 2022) are installed from CTAN's TeX Live archive when the user clicks Install.
- Summaries and descriptions come from the TeX Catalogue via TeX Live. Check its terms before distributing the app publicly.

- Each entry also carries `h`, the SHA-512 of the package's archive in `tlnet/archive`, and `z`, its size in bytes (the tlpdb's `containerchecksum` and `containersize`). Workbench refuses any CTAN download that doesn't match them (see `SECURITY.md`). The script refuses a tlpdb entry without them.

To refresh, run:

```
scripts/refresh_catalog.sh          # download, verify, regenerate, say what changed
scripts/refresh_catalog.sh --check  # the same, without changing the catalog
```

It needs GnuPG (`brew install gnupg`) and uses its own temporary keyring. It refuses to change anything unless all of these pass:

- `texlive.tlpdb.sha512.asc` is a good signature on `texlive.tlpdb.sha512` by TeX Live's key. The key is pinned by its full fingerprint, `C78B82D8C79512F79CC0D7C80D5E5D9106BAB6BC`, from TeX Live's "Verifying TeX Live files signed with GPG" page.
- The signature is not expired or revoked, is under 30 days old, and is no older than the one behind the current catalog, so a mirror can't roll the catalog back.
- The unpacked database matches the signed checksum.
- The new catalog looks complete.

All three files come from one mirror, over HTTPS. The script records where the catalog came from, and when TeX Live signed it, in `SOURCE.json`. Then rebuild (`scripts/build.sh`), run `scripts/test-changed.sh --only package-catalog,package-installer`, and review the diff like code.

Because downloads must match the catalog's checksums, a package updated on CTAN after the catalog was made is refused until the catalog is refreshed. Refresh it with each Workbench release.

The current catalog was checked with this script on 2026-12-02. Its database carries a good signature by TeX Live's key, made 2026-12-02 00:49 UTC, and the regenerated catalog was byte-identical to the one already here. See `SOURCE.json`.
