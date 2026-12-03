#!/bin/bash
# Refreshes the package catalog (Vendor/TeXCatalog/catalog.json) from TeX Live's package database,
# after checking that TeX Live signed it. The catalog's checksums are what every package download
# is checked against (see SECURITY.md), so nothing reaches it without a good signature.
#
#   scripts/refresh_catalog.sh               download, verify, regenerate, say what changed
#   scripts/refresh_catalog.sh --check       the same, but leave the catalog as it is
#   scripts/refresh_catalog.sh --from DIR    use texlive.tlpdb.xz, texlive.tlpdb.sha512 and
#                                            texlive.tlpdb.sha512.asc already in DIR
#   scripts/refresh_catalog.sh --key FILE    TeX Live's public key from FILE instead of a keyserver
#
# Needs GnuPG (brew install gnupg). It uses its own temporary keyring, not yours.
#
# Checks, in order; any failure stops it and changes nothing:
#   1. The three files come over HTTPS (redirects too) from one mirror, resolved once.
#   2. texlive.tlpdb.sha512.asc is a good signature on texlive.tlpdb.sha512 by TeX Live's key,
#      pinned below by its full fingerprint (whatever key a server hands out must match it),
#      with no expired or revoked key, and made in the last 30 days.
#   3. The signature is not older than the one behind the current catalog (no rollback to an
#      older database with older package versions).
#   4. The unpacked texlive.tlpdb has the SHA-512 in texlive.tlpdb.sha512.
#   5. The new catalog is plausible: over 3,000 packages, the core ones present, every one with
#      a checksum (make_catalog.py refuses otherwise).
set -euo pipefail
cd "$(dirname "$0")/.."

# TeX Live Distribution <tex-live@tug.org>, from tug.org/texlive/verify.html.
TEXLIVE_KEY=C78B82D8C79512F79CC0D7C80D5E5D9106BAB6BC
BASE=https://mirror.ctan.org/systems/texlive/tlnet/tlpkg
CATALOG=Vendor/TeXCatalog/catalog.json
SOURCE=Vendor/TeXCatalog/SOURCE.json
MAX_AGE_DAYS=30
CHECK=0; FROM=""; KEYFILE=""

while [ $# -gt 0 ]; do
    case "$1" in
        --check) CHECK=1 ;;
        --from) shift; FROM="${1:?--from needs a folder}" ;;
        --key) shift; KEYFILE="${1:?--key needs a file}" ;;
        -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
    esac
    shift
done

fail() { echo "Refusing to refresh the catalog: $*" >&2; exit 1; }
CURL=(curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL --max-filesize 104857600 --retry 2)

WORK="$(mktemp -d "${TMPDIR:-/tmp}/catalog-refresh.XXXXXX")"
trap 'rm -rf "${WORK:?}"' EXIT

# 1. The files, all from the same mirror.
FILES=(texlive.tlpdb.xz texlive.tlpdb.sha512 texlive.tlpdb.sha512.asc)
if [ -n "$FROM" ]; then
    for f in "${FILES[@]}"; do [ -f "$FROM/$f" ] || fail "$FROM has no $f."; cp "$FROM/$f" "$WORK/$f"; done
    MIRROR="local folder $FROM"
else
    # mirror.ctan.org sends each request to a nearby mirror; pin the first one so the three
    # files can't come from mirrors at different points in their sync.
    effective="$("${CURL[@]}" -o "$WORK/texlive.tlpdb.sha512" -w '%{url_effective}' "$BASE/texlive.tlpdb.sha512")" || fail "could not download from $BASE."
    MIRROR="${effective%/texlive.tlpdb.sha512}"
    case "$MIRROR" in https://*) ;; *) fail "the mirror's address isn't HTTPS: $MIRROR" ;; esac
    echo "Mirror: $MIRROR"
    for f in texlive.tlpdb.sha512.asc texlive.tlpdb.xz; do
        "${CURL[@]}" -o "$WORK/$f" "$MIRROR/$f" || fail "could not download $f from $MIRROR."
    done
fi

# 2. TeX Live's signature on the checksum file, with a private keyring.
command -v gpg >/dev/null || fail "GnuPG isn't installed. Install it (brew install gnupg) and run this again."
export GNUPGHOME="$WORK/gnupg"
mkdir -m 700 "$GNUPGHOME"
if [ -n "$KEYFILE" ]; then
    gpg --batch --quiet --import "$KEYFILE" 2>/dev/null || fail "could not import the key in $KEYFILE."
else
    gpg --batch --quiet --keyserver hkps://keyserver.ubuntu.com --recv-keys "$TEXLIVE_KEY" 2>/dev/null \
        || gpg --batch --quiet --auto-key-locate=clear,wkd --locate-keys tex-live@tug.org >/dev/null 2>&1 \
        || gpg --batch --quiet --keyserver hkps://keys.openpgp.org --recv-keys "$TEXLIVE_KEY" 2>/dev/null \
        || fail "could not get TeX Live's public key from a keyserver. Download it yourself and pass --key FILE."
fi
status="$(gpg --batch --status-fd 1 --verify "$WORK/texlive.tlpdb.sha512.asc" "$WORK/texlive.tlpdb.sha512" 2>/dev/null || true)"
if grep -Eq '^\[GNUPG:\] (BADSIG|ERRSIG|EXPSIG|EXPKEYSIG|REVKEYSIG|NO_PUBKEY)' <<<"$status"; then
    fail "the signature on texlive.tlpdb.sha512 is bad, expired, revoked or by an unknown key:
$(grep -E '^\[GNUPG:\] (BADSIG|ERRSIG|EXPSIG|EXPKEYSIG|REVKEYSIG|NO_PUBKEY)' <<<"$status")"
fi
grep -q '^\[GNUPG:\] GOODSIG' <<<"$status" || fail "texlive.tlpdb.sha512 has no good signature."
# VALIDSIG <signing key> <date> <time> … <primary key>: the primary key must be TeX Live's.
signer="$(awk '$2 == "VALIDSIG" { print $NF }' <<<"$status" | head -1)"
signed_at="$(awk '$2 == "VALIDSIG" { print $5 }' <<<"$status" | head -1)"
[ "$signer" = "$TEXLIVE_KEY" ] || fail "it was signed by $signer, not TeX Live's key $TEXLIVE_KEY."
[[ "$signed_at" =~ ^[0-9]+$ ]] || fail "could not read when it was signed."
now="$(date +%s)"
[ $((now - signed_at)) -le $((MAX_AGE_DAYS * 86400)) ] || fail "the signature is from $(date -r "$signed_at"), more than $MAX_AGE_DAYS days ago. The mirror may be stale or replaying an old database."
[ "$signed_at" -le $((now + 86400)) ] || fail "the signature is dated in the future ($(date -r "$signed_at"))."
echo "Signature: good, by TeX Live ($signer), made $(date -r "$signed_at")."

# 3. No rollback to an older database than the one the current catalog came from.
if [ -f "$SOURCE" ]; then
    previous="$(python3 -I -c 'import json,sys; print(int(json.load(open(sys.argv[1]))["signed_at"]))' "$SOURCE")" || fail "could not read $SOURCE."
    [ "$signed_at" -ge "$previous" ] || fail "this database was signed before the one behind the current catalog ($(date -r "$previous")): refusing to go back."
fi

# 4. Unpack (at most 200 MB) and check the database against the signed checksum.
python3 -I - "$WORK/texlive.tlpdb.xz" "$WORK/texlive.tlpdb" <<'PY' || fail "texlive.tlpdb.xz could not be unpacked."
import lzma, sys
limit, total = 200 * 1024 * 1024, 0
with lzma.open(sys.argv[1]) as source, open(sys.argv[2], "wb") as target:
    while chunk := source.read(1 << 20):
        total += len(chunk)
        if total > limit:
            sys.exit("larger than 200 MB unpacked")
        target.write(chunk)
PY
read -r expected name _ < "$WORK/texlive.tlpdb.sha512" || true
[ "${name:-}" = "texlive.tlpdb" ] || fail "texlive.tlpdb.sha512 is not the checksum of texlive.tlpdb (it names '${name:-nothing}')."
[[ "$expected" =~ ^[0-9a-f]{128}$ ]] || fail "texlive.tlpdb.sha512 holds no SHA-512 checksum."
actual="$(shasum -a 512 "$WORK/texlive.tlpdb" | awk '{ print $1 }')"
[ "$actual" = "$expected" ] || fail "texlive.tlpdb doesn't match its signed checksum."
echo "Database: matches the signed checksum."

# 5. Regenerate, check it is plausible, and say what changed.
python3 -I scripts/make_catalog.py "$WORK/texlive.tlpdb" "$WORK/catalog.json" >/dev/null || fail "make_catalog.py refused the database."
python3 -I - "$CATALOG" "$WORK/catalog.json" <<'PY' || fail "the new catalog doesn't look right."
import json, sys
def load(path):
    try:
        return {p["n"]: p for p in json.load(open(path))["packages"]}
    except FileNotFoundError:
        return {}
old, new = load(sys.argv[1]), load(sys.argv[2])
core = ["tools", "graphics", "hyperref", "geometry", "xcolor", "tcolorbox", "siunitx", "fixdif"]
if len(new) < 3000 or any(name not in new for name in core):
    sys.exit(f"{len(new)} packages; missing core packages: {[n for n in core if n not in new]}")
added = sorted(set(new) - set(old))
removed = sorted(set(old) - set(new))
updated = sorted(n for n in set(new) & set(old) if new[n].get("h") != old[n].get("h"))
print(f"Catalog: {len(new)} packages ({len(added)} new, {len(removed)} removed, {len(updated)} updated).")
for label, names in (("New", added), ("Removed", removed), ("Updated", updated)):
    if names:
        print(f"  {label}: {', '.join(names[:25])}{' …' if len(names) > 25 else ''}")
PY

if [ "$CHECK" = 1 ]; then
    echo "--check: the catalog is unchanged."
    exit 0
fi
cp "$WORK/catalog.json" "$CATALOG"
python3 -I - "$SOURCE" "$MIRROR" "$expected" "$signed_at" "$signer" <<'PY'
import json, sys, time
path, mirror, checksum, signed_at, signer = sys.argv[1:]
record = {"tlpdb_sha512": checksum, "signed_at": int(signed_at),
          "signed": time.strftime("%Y-%m-%d %H:%M UTC", time.gmtime(int(signed_at))),
          "signer": signer, "mirror": mirror,
          "generated": time.strftime("%Y-%m-%d %H:%M UTC", time.gmtime())}
with open(path, "w") as out:
    json.dump(record, out, indent=2)
    out.write("\n")
PY
echo "Wrote $CATALOG and $SOURCE."
echo "Next: scripts/build.sh, then scripts/test-changed.sh --only package-catalog,package-installer, and review the diff before committing."
