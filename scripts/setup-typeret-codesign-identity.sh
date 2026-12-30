#!/usr/bin/env bash
set -euo pipefail

IDENTITY="${TYPERET_CODESIGN_IDENTITY:-typeret Local Code Signing}"
KEYCHAIN="${TYPERET_CODESIGN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
DAYS="${TYPERET_CODESIGN_DAYS:-3650}"
P12_PASSWORD="${TYPERET_CODESIGN_P12_PASSWORD:-typeret-local-codesign}"

identity_exists() {
  security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -F "\"$IDENTITY\"" >/dev/null
}

if identity_exists; then
  echo "Code signing identity already exists: $IDENTITY"
  exit 0
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/typeret-codesign.XXXXXX")"
cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

OPENSSL_CONFIG="$WORK_DIR/openssl.cnf"
KEY_PEM="$WORK_DIR/identity.key.pem"
CERT_PEM="$WORK_DIR/identity.cert.pem"
P12_FILE="$WORK_DIR/identity.p12"

cat > "$OPENSSL_CONFIG" <<EOF
[ req ]
default_bits = 2048
default_md = sha256
distinguished_name = dn
x509_extensions = typeret_codesign
prompt = no

[ dn ]
CN = $IDENTITY

[ typeret_codesign ]
basicConstraints = critical,CA:TRUE
keyUsage = critical,digitalSignature,keyCertSign
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF

openssl req \
  -new \
  -newkey rsa:2048 \
  -nodes \
  -keyout "$KEY_PEM" \
  -x509 \
  -days "$DAYS" \
  -out "$CERT_PEM" \
  -config "$OPENSSL_CONFIG" \
  -sha256 >/dev/null 2>&1

openssl pkcs12 \
  -export \
  -inkey "$KEY_PEM" \
  -in "$CERT_PEM" \
  -out "$P12_FILE" \
  -name "$IDENTITY" \
  -passout "pass:$P12_PASSWORD" >/dev/null 2>&1

security import "$P12_FILE" \
  -k "$KEYCHAIN" \
  -P "$P12_PASSWORD" \
  -T /usr/bin/codesign \
  -T /usr/bin/security >/dev/null

security add-trusted-cert \
  -r trustRoot \
  -p codeSign \
  -k "$KEYCHAIN" \
  "$CERT_PEM" >/dev/null

if identity_exists; then
  echo "Created code signing identity: $IDENTITY"
  echo "Keychain: $KEYCHAIN"
  echo "If macOS asks whether codesign may access the key during build, choose Always Allow."
  echo "After the next install, remove and re-add TyperetInputMethod.app in Accessibility once so TCC records the stable signature."
else
  echo "error: created certificate, but no valid code signing identity was found in $KEYCHAIN" >&2
  exit 1
fi
