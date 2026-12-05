#!/bin/bash
# Creates a local code-signing identity, "Bivio Local Signing", in your login keychain, for
# scripts/install.sh. Optional: without it, installs are signed ad hoc as before.
#
# Why: an ad-hoc signature is a fingerprint of the exact build, so macOS treats every update as a
# new app and asks again for its privacy permissions (Documents access, for example). Signed with
# one identity, every build is the same app to macOS ("identifier local.bivio.editor and
# certificate leaf = <this certificate>"), and permissions carry over updates.
#
# The certificate is self-signed and lives only on this Mac: it isn't trusted by anything, isn't a
# Developer ID, and doesn't let Bivio past Gatekeeper on other Macs. The private key is created in a
# private temporary folder, imported into the login keychain as non-extractable (it can sign, never
# be copied out), and the files are deleted. Only codesign may use the key; the first time it does,
# macOS asks for your login password: choose Always Allow.
#
# Remove it again with:  security delete-identity -c "Bivio Local Signing"
set -euo pipefail
NAME="${BIVIO_SIGNING_IDENTITY:-Bivio Local Signing}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -qF "\"$NAME\""; then
    echo "\"$NAME\" is already in your login keychain; nothing to do."; exit 0
fi
OPENSSL=/usr/bin/openssl; [ -x "$OPENSSL" ] || OPENSSL=openssl
WORK=$(mktemp -d /private/tmp/bivio-signing.XXXXXX); chmod 700 "$WORK"
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/cert.cnf" <<EOF
[req]
distinguished_name=dn
prompt=no
x509_extensions=ext
[dn]
CN=$NAME
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
subjectKeyIdentifier=hash
EOF
"$OPENSSL" req -x509 -newkey rsa:3072 -nodes -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -days 3650 -config "$WORK/cert.cnf" 2>/dev/null
# A one-time password for the transfer file only; the file is deleted on exit.
TRANSFER=$("$OPENSSL" rand -hex 24)
LEGACY=""; "$OPENSSL" version | grep -q '^OpenSSL 3' && LEGACY="-legacy"   # a format macOS's security tool reads
"$OPENSSL" pkcs12 -export $LEGACY -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" -out "$WORK/identity.p12" -passout "pass:$TRANSFER"
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$TRANSFER" -x -T /usr/bin/codesign >/dev/null
security find-identity -p codesigning "$KEYCHAIN" | grep -qF "\"$NAME\"" || { echo "The identity didn't appear in the login keychain." >&2; exit 1; }
FINGERPRINT=$("$OPENSSL" x509 -in "$WORK/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
echo "Created \"$NAME\" in your login keychain (certificate SHA-1 $FINGERPRINT, valid 10 years)."
echo "scripts/install.sh now signs with it. The first install asks for your login password once (Always Allow),"
echo "and macOS asks for Bivio's permissions one last time; later updates keep them."
