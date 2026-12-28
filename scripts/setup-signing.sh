#!/bin/zsh
# One-time: creates a local, self-signed code-signing identity called
# "Lagoon Local" in your login keychain.
#
# Why: macOS ties privacy permissions (Accessibility, Automation, …) to the
# app's signature. Ad-hoc signatures change on every build, so you would have
# to re-grant permissions after each rebuild. A stable local identity fixes that.
# The private key stays in your keychain. Release zips carry only the public
# certificate, which Lagoon's updater uses to check that an update is yours.
# Keep a backup of the identity (Keychain Access › Export): without it, copies
# already installed will refuse your later releases.
set -euo pipefail

NAME="Lagoon Local"
if security find-identity -p codesigning | grep -q "\"$NAME\""; then
  echo "✓ \"$NAME\" already exists"; exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" >/dev/null 2>&1
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -out "$TMP/id.p12" -passout pass:lagoon -legacy 2>/dev/null \
  || openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
       -out "$TMP/id.p12" -passout pass:lagoon

security import "$TMP/id.p12" -k ~/Library/Keychains/login.keychain-db \
  -P lagoon -T /usr/bin/codesign
echo "✓ created \"$NAME\". Rebuild with scripts/build-app.sh"
