#!/bin/sh
# Wspólne funkcje pęku kluczy podpisu lokalnego (dołączane przez `.` w make-signing-identity.sh i build-app.sh).
# Pęk ma losowe hasło przechowywane w login.keychain jako hasło ogólne BEZ zaufanych programów (`-T ""`): każde odczytanie
# wymaga zgody użytkownika w okienku systemu. Bez tego dowolny proces użytkownika mógłby podpisać własny program tożsamością
# autoMate i przejąć jej zgody systemowe (Pełny dostęp do dysku, Automatyzacja…). Hasło nie trafia na listę procesów: polecenia
# z hasłem idą przez stdin `security -i`.
SIGN_NAME="autoMate Local Signing"
SIGN_KC="$HOME/Library/Keychains/automate-signing.keychain-db"
SIGN_ITEM_SERVICE="autoMate Local Signing keychain"
SIGN_ITEM_ACCOUNT="automate-signing"
SIGN_LOCK_AFTER=300

# Hasło z login.keychain (system pyta o zgodę); pusty wynik, gdy go nie ma albo odmówiono.
signing_password() {
  security find-generic-password -a "$SIGN_ITEM_ACCOUNT" -s "$SIGN_ITEM_SERVICE" -w 2>/dev/null || true
}

# Wykonuje jedno polecenie `security` czytane ze stdin (argumenty z hasłem nie są widoczne w `ps`).
security_stdin() { printf '%s\n' "$1" | security -i >/dev/null 2>&1; }

# 0, gdy pęk został odblokowany zapamiętanym hasłem.
unlock_signing_keychain() {
  [ -f "$SIGN_KC" ] || return 1
  pw=$(signing_password)
  [ -n "$pw" ] || return 1
  security_stdin "unlock-keychain -p \"$pw\" \"$SIGN_KC\""
}

lock_signing_keychain() { [ -f "$SIGN_KC" ] && security lock-keychain "$SIGN_KC" 2>/dev/null || true; }

# Pęk utworzony starszą wersją skryptu ma puste hasło.
signing_keychain_has_empty_password() { [ -f "$SIGN_KC" ] && security unlock-keychain -p "" "$SIGN_KC" 2>/dev/null; }
