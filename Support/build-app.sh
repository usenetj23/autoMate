#!/bin/sh
# Buduje pakiet autoMate.app (tożsamość dla TCC i UserNotifications) poza OneDrive.
#   Support/build-app.sh [katalog-docelowy.app]   (domyślnie /Applications/autoMate.app)
# Zmienne: CONFIGURATION (debug|release, domyślnie debug), CODESIGN_IDENTITY (domyślnie "-" = ad-hoc).
# Uwaga: podpis ad-hoc zmienia się z każdą przebudową, więc macOS może ponownie zapytać o zgody;
# stabilną tożsamość daje dopiero certyfikat Developer ID / Apple Development.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRATCH="${AUTOMATE_SCRATCH:-$HOME/Library/Caches/autoMate/.build}"
DEST="${1:-/Applications/autoMate.app}"
CONFIGURATION="${CONFIGURATION:-debug}"

# `rm -rf "$DEST"` poniżej: dopuszczamy wyłącznie ścieżkę *.app, rozwiniętą do absolutnej PRZED `cd`
# (argument względny liczy się od katalogu, z którego wywołano skrypt), i tylko nowy lub wcześniejszy pakiet.
case "$DEST" in
  /*) ;;
  *) DEST="$(pwd)/$DEST" ;;
esac
case "$DEST" in
  *.app) ;;
  *) echo "build-app.sh: katalog docelowy musi kończyć się na .app: $DEST" >&2; exit 64 ;;
esac
if [ -e "$DEST" ] && [ ! -f "$DEST/Contents/Info.plist" ]; then
  echo "build-app.sh: $DEST istnieje i nie wygląda na pakiet aplikacji; odmawiam usunięcia" >&2; exit 64
fi

cd "$ROOT"
swift build -c "$CONFIGURATION" --scratch-path "$SCRATCH" --product automate >&2
BIN="$(swift build -c "$CONFIGURATION" --scratch-path "$SCRATCH" --show-bin-path)/automate"

rm -rf "$DEST"
mkdir -p "$(dirname "$DEST")"
mkdir -p "$DEST/Contents/MacOS"
cp "$BIN" "$DEST/Contents/MacOS/automate"
cp Support/Info.plist "$DEST/Contents/Info.plist"
# Klucz aktualizacji tylko w wydaniu (AUTOMATE_RELEASE=1): kompilacja robocza ze Sparkle zastąpiłaby się wydaniem z GitHuba, a inny
# podpis to utrata zgód systemowych. Bez klucza AppUpdater się nie uruchamia, a Ustawienia mówią, że ta kompilacja go nie ma.
if [ "${AUTOMATE_RELEASE:-0}" != "1" ]; then
  /usr/libexec/PlistBuddy -c "Delete :SUPublicEDKey" "$DEST/Contents/Info.plist" >/dev/null 2>&1 || true
  echo "build-app.sh: kompilacja robocza bez klucza aktualizacji (wydanie: AUTOMATE_RELEASE=1)" >&2
fi
# Ikona pakietu (Support/make-icon.swift generuje Support/AppIcon.icns); bez niej Finder i Ustawienia pokazują biały kwadrat.
if [ -f Support/AppIcon.icns ]; then
  mkdir -p "$DEST/Contents/Resources"
  cp Support/AppIcon.icns "$DEST/Contents/Resources/AppIcon.icns"
fi
# Teksty interfejsu i opisów zgód po angielsku i polsku (Support/strings.py sprawdza, czy są kompletne).
mkdir -p "$DEST/Contents/Resources"
cp -R Support/en.lproj Support/pl.lproj "$DEST/Contents/Resources/"
# Akcje w aplikacji Skróty (App Intents): SwiftPM nie generuje Metadata.appintents, więc robimy to ręcznie procesorem z Xcode na stałych
# wartościach, które kompilator i tak emituje (Sources/automate/Intents.swift). Bez tego Skróty nie widzą akcji autoMate.
CFG_DIR=$(printf '%s' "$CONFIGURATION" | awk '{print toupper(substr($0,1,1)) substr($0,2)}')
OBJ_DIR="$SCRATCH/out/Intermediates.noindex/autoMate.build/$CFG_DIR/automate-p.build/Objects-normal/$(uname -m)"
APM=$(xcrun --find appintentsmetadataprocessor 2>/dev/null || true)
if [ -n "$APM" ] && ls "$OBJ_DIR"/*.swiftconstvalues >/dev/null 2>&1; then
  WORK=$(mktemp -d)
  ls "$ROOT"/Sources/automate/*.swift > "$WORK/sources.txt"
  ls "$OBJ_DIR"/*.swiftconstvalues > "$WORK/const.txt"
  mkdir -p "$DEST/Contents/Resources"
  XV=$(xcodebuild -version 2>/dev/null | awk '/Build version/ {print $3}')
  if "$APM" --output "$DEST/Contents/Resources" --toolchain-dir "$(dirname "$(dirname "$(dirname "$APM")")")" --module-name automate \
      --sdk-root "$(xcrun --show-sdk-path)" --xcode-version "${XV:-0}" --platform-family macOS --deployment-target 14.0 \
      --target-triple "$(uname -m)-apple-macos14.0" --source-file-list "$WORK/sources.txt" --swift-const-vals-list "$WORK/const.txt" >&2 \
      && [ -d "$DEST/Contents/Resources/Metadata.appintents" ]; then
    echo "build-app.sh: dodano Metadata.appintents (akcje Skrótów)" >&2
  else
    echo "build-app.sh: UWAGA: nie udało się wygenerować Metadata.appintents; Skróty nie zobaczą akcji autoMate" >&2
  fi
  rm -rf "$WORK"
else
  echo "build-app.sh: UWAGA: brak procesora App Intents albo stałych wartości; Skróty nie zobaczą akcji autoMate" >&2
fi
# Sparkle (aktualizacje): framework z artefaktu SwiftPM do Contents/Frameworks (rpath ustawia Package.swift). Usługi XPC są potrzebne
# tylko aplikacjom w sandboksie; bez nich podpis to cztery kroki (docs/NOTARYZACJA.md).
SPARKLE="$SCRATCH/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
if [ ! -d "$SPARKLE" ]; then
  echo "build-app.sh: brak $SPARKLE (swift build powinien był go pobrać)" >&2; exit 1
fi
mkdir -p "$DEST/Contents/Frameworks"
ditto "$SPARKLE" "$DEST/Contents/Frameworks/Sparkle.framework"
rm -rf "$DEST/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$DEST/Contents/Frameworks/Sparkle.framework/XPCServices"
# Licencja MIT wymaga dołączenia noty do każdej kopii.
cp "$SCRATCH/artifacts/sparkle/Sparkle/LICENSE" "$DEST/Contents/Resources/Sparkle-LICENSE.txt"
# SwiftPM dopisuje rpath do katalogu budowania (ścieżka z nazwą użytkownika); w pakiecie framework jest w Contents/Frameworks.
otool -l "$DEST/Contents/MacOS/automate" | awk '/LC_RPATH/ {getline; getline; print $2}' | while read -r rp; do
  case "$rp" in "$SCRATCH"/*) install_name_tool -delete_rpath "$rp" "$DEST/Contents/MacOS/automate" ;; esac
done
FW="$DEST/Contents/Frameworks/Sparkle.framework"

# Podpis: stabilna lokalna tożsamość (Support/make-signing-identity.sh) daje ten sam „wymóg wskazany” przy każdej przebudowie, więc
# zgody systemowe (Pełny dostęp do dysku, Lokalizacja, Automatyzacja) nie giną. Bez niej: podpis ad-hoc (nowy cdhash przy każdej budowie).
# Hardened runtime także w kompilacji lokalnej: bez niego dowolny proces użytkownika wstrzykuje bibliotekę przez DYLD_INSERT_LIBRARIES
# i działa ze zgodami autoMate (sprawdzone). Podpis lokalny i ad-hoc nie ma Team ID, więc walidacja bibliotek odrzuciłaby Sparkle:
# te kompilacje dostają wyjątek `disable-library-validation` (zmienne DYLD_* nadal są blokowane). Developer ID ma Team ID i go nie potrzebuje.
ENTITLEMENTS="$(dirname "$0")/autoMate.entitlements"
LOCAL_ENTITLEMENTS=$(mktemp -t automate-entitlements)
cp "$ENTITLEMENTS" "$LOCAL_ENTITLEMENTS"
/usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "$LOCAL_ENTITLEMENTS" >/dev/null
# Pęk ma hasło w login.keychain: system pyta o zgodę na jego odczyt (wybierz „Zezwól”, nie „Zawsze zezwalaj”).
. "$(dirname "$0")/signing-keychain.sh"
if [ -z "${CODESIGN_IDENTITY:-}" ] && signing_keychain_has_empty_password; then
  echo "build-app.sh: UWAGA: pęk podpisu nie ma hasła; uruchom Support/make-signing-identity.sh (nada je)" >&2
fi
if [ -z "${CODESIGN_IDENTITY:-}" ] && { signing_keychain_has_empty_password || unlock_signing_keychain; } \
   && security find-certificate -c "$SIGN_NAME" "$SIGN_KC" >/dev/null 2>&1; then
  trap 'lock_signing_keychain; rm -f "$LOCAL_ENTITLEMENTS"' EXIT
  # Sparkle od środka na zewnątrz, bez --deep (kolejność z dokumentacji Sparkle).
  for part in "$FW/Versions/B/Autoupdate" "$FW/Versions/B/Updater.app" "$FW"; do
    codesign --force --keychain "$SIGN_KC" --sign "$SIGN_NAME" "$part" >&2
  done
  codesign --force --keychain "$SIGN_KC" --sign "$SIGN_NAME" --identifier pl.automate.daemon \
    --options runtime --entitlements "$LOCAL_ENTITLEMENTS" "$DEST" >&2
  lock_signing_keychain
  echo "build-app.sh: podpisano stabilną tożsamością „$SIGN_NAME”" >&2
else
  echo "build-app.sh: UWAGA: podpis ad-hoc; zgody systemowe mogą zniknąć po przebudowie (uruchom Support/make-signing-identity.sh)" >&2
  for part in "$FW/Versions/B/Autoupdate" "$FW/Versions/B/Updater.app" "$FW"; do
    codesign --force --sign "${CODESIGN_IDENTITY:--}" "$part" >&2
  done
  if [ "${CODESIGN_IDENTITY:--}" = "-" ]; then APP_ENTITLEMENTS="$LOCAL_ENTITLEMENTS"; else APP_ENTITLEMENTS="$ENTITLEMENTS"; fi
  codesign --force --sign "${CODESIGN_IDENTITY:--}" --identifier pl.automate.daemon \
    --options runtime --entitlements "$APP_ENTITLEMENTS" "$DEST" >&2
fi
rm -f "$LOCAL_ENTITLEMENTS"
echo "$DEST"
