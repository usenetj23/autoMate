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
# Podpis: stabilna lokalna tożsamość (Support/make-signing-identity.sh) daje ten sam „wymóg wskazany” przy każdej przebudowie, więc
# zgody systemowe (Pełny dostęp do dysku, Lokalizacja, Automatyzacja) nie giną. Bez niej: podpis ad-hoc (nowy cdhash przy każdej budowie).
SIGN_KC="$HOME/Library/Keychains/automate-signing.keychain-db"
if [ -z "${CODESIGN_IDENTITY:-}" ] && [ -f "$SIGN_KC" ] && security unlock-keychain -p "" "$SIGN_KC" 2>/dev/null \
   && security find-certificate -c "autoMate Local Signing" "$SIGN_KC" >/dev/null 2>&1; then
  codesign --force --keychain "$SIGN_KC" --sign "autoMate Local Signing" --identifier pl.automate.daemon "$DEST" >&2
  echo "build-app.sh: podpisano stabilną tożsamością „autoMate Local Signing”" >&2
else
  echo "build-app.sh: UWAGA: podpis ad-hoc; zgody systemowe mogą zniknąć po przebudowie (uruchom Support/make-signing-identity.sh)" >&2
  codesign --force --sign "${CODESIGN_IDENTITY:--}" --identifier pl.automate.daemon "$DEST" >&2
fi
echo "$DEST"
