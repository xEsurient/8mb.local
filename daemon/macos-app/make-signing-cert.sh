#!/bin/bash
# One-time: create a local self-signed code-signing certificate "8mb.local Code Signing"
# in your login keychain. build.sh then signs the app with it, so the app keeps the
# same identity across rebuilds and macOS remembers your privacy approvals.
#
# The certificate only signs the app on this Mac; it is not trusted by anyone else.
# Remove it any time in Keychain Access (login > My Certificates).

set -euo pipefail

NAME="8mb.local Code Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if grep -qF "\"$NAME\"" <<<"$(security find-identity -p codesigning 2>/dev/null || true)"; then
    echo "'$NAME' already exists in your keychain. Nothing to do."
    exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" << 'EOF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = 8mb.local Code Signing
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

# Use the system LibreSSL: its PKCS#12 output is what 'security import' expects.
OPENSSL=/usr/bin/openssl
PASS="$($OPENSSL rand -hex 16)"
$OPENSSL req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
    -config "$TMP/cert.cnf" -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
$OPENSSL pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -name "$NAME" -passout "pass:$PASS" -out "$TMP/cert.p12"

security import "$TMP/cert.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign
echo "Imported '$NAME'."

if grep -qF "\"$NAME\"" <<<"$(security find-identity -p codesigning 2>/dev/null || true)"; then
    echo "Ready: build.sh / install.sh will sign with it."
    echo "The first signing may show a keychain prompt for codesign. Choose 'Always Allow'."
else
    echo "Warning: the certificate was imported but codesign does not list it yet." >&2
    echo "Open Keychain Access, find '$NAME', and under Trust set 'Code Signing' to 'Always Trust'." >&2
    exit 1
fi
