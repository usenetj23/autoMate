#!/bin/sh
# Tworzy lokalną tożsamość podpisu kodu „autoMate Local Signing” w OSOBNYM pęku kluczy (poza login.keychain), żeby kolejne
# przebudowy autoMate.app miały ten sam „wymóg wskazany” (identyfikator + certyfikat), a nie nowy cdhash przy każdej budowie.
# Dzięki temu zgody systemowe (Pełny dostęp do dysku, Lokalizacja, Automatyzacja…) przetrwają przebudowy i restarty.
# Pęk ma losowe hasło (zob. signing-keychain.sh); pęk bez hasła ze starszej wersji dostaje hasło (migracja).
# Nie zmienia listy pęków. Idempotentne.
set -eu
. "$(dirname "$0")/signing-keychain.sh"

protect_keychain() {
  pw=$(openssl rand -hex 32)
  security_stdin "set-keychain-password -o \"\" -p \"$pw\" \"$SIGN_KC\"" || { echo "nie udało się ustawić hasła pęku" >&2; exit 1; }
  security delete-generic-password -a "$SIGN_ITEM_ACCOUNT" -s "$SIGN_ITEM_SERVICE" >/dev/null 2>&1 || true
  # -T "": żaden program nie czyta hasła bez zgody użytkownika
  security_stdin "add-generic-password -a \"$SIGN_ITEM_ACCOUNT\" -s \"$SIGN_ITEM_SERVICE\" -T \"\" -w \"$pw\"" \
    || { echo "nie udało się zapisać hasła w login.keychain" >&2; exit 1; }
  security set-keychain-settings -l -u -t "$SIGN_LOCK_AFTER" "$SIGN_KC"   # blokada po uśpieniu i po 5 min
  security lock-keychain "$SIGN_KC"
}

if signing_keychain_has_empty_password; then
  if security find-certificate -c "$SIGN_NAME" "$SIGN_KC" >/dev/null 2>&1; then
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$SIGN_KC" >/dev/null 2>&1 || true
    protect_keychain
    echo "tożsamość już istniała: pęk dostał hasło (zapisane w login.keychain)"; exit 0
  fi
elif [ -f "$SIGN_KC" ]; then
  if unlock_signing_keychain && security find-certificate -c "$SIGN_NAME" "$SIGN_KC" >/dev/null 2>&1; then
    lock_signing_keychain
    echo "tożsamość już istnieje: $SIGN_NAME"; exit 0
  fi
  echo "pęk $SIGN_KC istnieje, ale nie da się go odblokować zapamiętanym hasłem; usuń go ręcznie i uruchom skrypt ponownie" >&2
  exit 1
fi

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/openssl.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $SIGN_NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
P12PW=$(openssl rand -hex 16)
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -days 3650 -config "$WORK/openssl.cnf" 2>/dev/null
openssl pkcs12 -export -legacy -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/id.p12" -passout "pass:$P12PW" 2>/dev/null \
  || openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/id.p12" -passout "pass:$P12PW"
[ -f "$SIGN_KC" ] || security create-keychain -p "" "$SIGN_KC"
security unlock-keychain -p "" "$SIGN_KC"
security_stdin "import \"$WORK/id.p12\" -k \"$SIGN_KC\" -P \"$P12PW\" -T /usr/bin/codesign"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$SIGN_KC" >/dev/null 2>&1 || true
protect_keychain
echo "utworzono tożsamość: $SIGN_NAME ($SIGN_KC)"
