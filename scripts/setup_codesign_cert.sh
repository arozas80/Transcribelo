#!/bin/bash
# Create a stable self-signed codesigning identity "Transcribelo Developer" in the
# login keychain, so `./build.sh` signs Transcribelo.app with a STABLE identity instead
# of ad-hoc. A stable identity keeps the code signature's designated requirement
# constant across rebuilds, which is what makes macOS TCC permission grants
# (Microphone / Accessibility / Input Monitoring) persist instead of being reset
# every rebuild (ad-hoc signing changes the cdhash each time → grants invalidated).
#
# One-time setup. Run from anywhere: bash scripts/setup_codesign_cert.sh
# Requires only Command Line Tools (no full Xcode). LibreSSL's openssl is fine.
set -e

IDENTITY="Transcribelo Developer"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

# Idempotent: don't create a second identity if one already exists.
if security find-identity -p codesigning -v 2>/dev/null | grep -q "$IDENTITY"; then
  echo "✅ '$IDENTITY' already exists in the login keychain — nothing to do."
  echo "   To recreate it, first remove it:"
  echo "     security delete-identity -c '$IDENTITY' '$KEYCHAIN'"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# OpenSSL config for a self-signed CODE-SIGNING certificate (10 years).
cat > "$TMP/cs.cnf" <<EOF
[req]
distinguished_name = dn
prompt = no
x509_extensions = v3_cs

[dn]
CN = $IDENTITY
O = $IDENTITY
OU = Local Development

[v3_cs]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature, keyCertSign
extendedKeyUsage = codeSigning
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer
EOF

echo "▶ Generating self-signed code-signing certificate (valid 10 years)…"
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$TMP/vf.key" -out "$TMP/vf.crt" \
  -days 3650 -config "$TMP/cs.cnf" >/dev/null 2>&1

# Random password for the throwaway .p12 (never reused).
PW="$(openssl rand -hex 16)"
openssl pkcs12 -export -out "$TMP/vf.p12" \
  -inkey "$TMP/vf.key" -in "$TMP/vf.crt" \
  -name "$IDENTITY" -passout "pass:$PW" >/dev/null 2>&1

echo "▶ Importing into login keychain (granting /usr/bin/codesign access)…"
# -T /usr/bin/codesign  → allow codesign to use the private key.
# The FIRST `codesign` run may still show a one-time "Allow" dialog; click "Always Allow".
security import "$TMP/vf.p12" -k "$KEYCHAIN" -P "$PW" -T /usr/bin/codesign

# Wipe the temp key material (the key now lives only in the keychain).
rm -f "$TMP/vf.key" "$TMP/vf.p12"

echo "▶ Verifying…"
if security find-identity -p codesigning -v | grep -q "$IDENTITY"; then
  echo "✅ '$IDENTITY' is now a valid codesigning identity:"
  security find-identity -p codesigning -v | grep "$IDENTITY"
  echo
  echo "   Next: run ./build.sh — it will sign with '$IDENTITY' and TCC grants will"
  echo "   persist across rebuilds. If macOS shows a one-time “codesign wants to use"
  echo "   key '$IDENTITY'” dialog, click Always Allow."
else
  echo "⚠️  Import did not register a codesigning identity. Check the keychain." >&2
  exit 1
fi