#!/usr/bin/env bash
# Run once on your Mac. Makes a certificate of your own for signing Swoop, so that macOS sees each rebuild as the same
# app and keeps its permissions. The private key is made here and stays in your login keychain.
set -euo pipefail

name="Swoop Local Signing"
keychain="$HOME/Library/Keychains/login.keychain-db"
if security find-identity -v -p codesigning | grep -q "\"$name\""; then
    echo "The certificate \"$name\" is already there."
    exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
chmod 700 "$work"

cat > "$work/config" <<CONFIG
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONFIG

# The system's own openssl writes files that "security" can read.
openssl=/usr/bin/openssl
once="$("$openssl" rand -hex 16)"
"$openssl" req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/config" \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
"$openssl" pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$name" \
    -out "$work/identity.p12" -passout "pass:$once"
security import "$work/identity.p12" -k "$keychain" -P "$once" -T /usr/bin/codesign
echo "macOS will now ask for your password, to trust the certificate for signing code."
security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$work/cert.pem"

echo "Done. Now run: bash scripts/install.sh"
echo "If macOS asks whether codesign may use the key, choose Always Allow."
