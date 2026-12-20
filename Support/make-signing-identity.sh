#!/bin/sh
# Tworzy lokalną tożsamość podpisu kodu „autoMate Local Signing” w OSOBNYM pęku kluczy (bez hasła, poza login.keychain), żeby kolejne
# przebudowy autoMate.app miały ten sam „wymóg wskazany” (identyfikator + certyfikat), a nie nowy cdhash przy każdej budowie.
# Dzięki temu zgody systemowe (Pełny dostęp do dysku, Lokalizacja, Automatyzacja…) przetrwają przebudowy i restarty.
# Nie dotyka login.keychain ani listy pęków. Idempotentne: gdy tożsamość już jest, nic nie robi.
set -eu
NAME="autoMate Local Signing"
KC="$HOME/Library/Keychains/automate-signing.keychain-db"
if [ -f "$KC" ] && security unlock-keychain -p "" "$KC" 2>/dev/null && security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then
  echo "tożsamość już istnieje: $NAME"; exit 0
fi
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/openssl.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -days 3650 -config "$WORK/openssl.cnf" 2>/dev/null
openssl pkcs12 -export -legacy -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/id.p12" -passout pass:automate 2>/dev/null \
  || openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/id.p12" -passout pass:automate
[ -f "$KC" ] || security create-keychain -p "" "$KC"
security set-keychain-settings "$KC"                 # bez automatycznego blokowania
security unlock-keychain -p "" "$KC"
security import "$WORK/id.p12" -k "$KC" -P automate -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$KC" >/dev/null 2>&1 || true
echo "utworzono tożsamość: $NAME ($KC)"
