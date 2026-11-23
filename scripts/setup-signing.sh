#!/bin/zsh
# One-time: creates a local, self-signed code-signing identity called
# "Dynamic Lake Local" in your login keychain.
#
# Why: macOS ties privacy permissions (Accessibility, Automation, …) to the
# app's signature. Ad-hoc signatures change on every build, so you would have
# to re-grant permissions after each rebuild. A stable local identity fixes that.
# It is only trusted for code signing on this Mac and is never uploaded anywhere.
set -euo pipefail

NAME="Dynamic Lake Local"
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
  -out "$TMP/id.p12" -passout pass:dynamiclake -legacy 2>/dev/null \
  || openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
       -out "$TMP/id.p12" -passout pass:dynamiclake

security import "$TMP/id.p12" -k ~/Library/Keychains/login.keychain-db \
  -P dynamiclake -T /usr/bin/codesign
echo "✓ created \"$NAME\". Rebuild with scripts/build-app.sh"
