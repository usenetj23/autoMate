# Notaryzacja wydania

Jak wydać autoMate tak, żeby macOS otwierał go bez `xattr -dr com.apple.quarantine`: budowa, podpis certyfikatem
Developer ID, notaryzacja w Apple, dołączenie biletu (staple) i publikacja.

Stan na 20 grudnia 2026: całą drogę przeszło wydanie 0.1.8. Apple je przyjęło, a `spctl` pokazuje `Notarized Developer ID`.
Funkcji z punktu [Sprawdź aplikację](#5-sprawdź-aplikację) nie sprawdzono jeszcze po kolei.

## Fakty o aplikacji

| | |
|---|---|
| Identyfikator | `pl.automate.daemon` (nie zmieniać: macOS wiąże z nim zgody) |
| Zawartość | jeden plik wykonywalny arm64 (`automate`), bez frameworków i pomocników, więc wystarcza jeden podpis (bez `--deep`) |
| Wersja | `CFBundleShortVersionString` i `CFBundleVersion` w `Support/Info.plist` |
| Profil (provisioning profile) | niepotrzebny |
| Plik wydania | `autoMate-<wersja>-macos-arm64.zip` i jego `.sha256`, tag `v<wersja>` |

## Raz: Mac, który podpisuje

Certyfikat i dane logowania do notaryzacji należą do konta deweloperskiego, a nie do jednej aplikacji. Mac, na którym wydawany
jest eNGF, ma już jedno i drugie. Sprawdzenie:

```bash
security find-identity -v -p codesigning
xcrun notarytool history --keychain-profile engf-notary-2
```

Pierwsze polecenie musi pokazać tożsamość `Developer ID Application`, drugie `Successfully received submission history`.

Na innym Macu:

1. Certyfikat: w Dostępie do pęku kluczy na starym Macu wyeksportuj „Developer ID Application” razem z kluczem prywatnym do
   pliku `.p12` z hasłem i otwórz go na nowym. Nie twórz nowego certyfikatu dla każdego Maca, ich liczba jest ograniczona.
2. Notaryzacja: utwórz hasło aplikacji na <https://account.apple.com> i wykonaj polecenie poniżej. Zapyta o to hasło i zapisze
   je w Pęku kluczy.

   ```bash
   xcrun notarytool store-credentials engf-notary-2 --apple-id <Apple ID> --team-id <zespół>
   ```

Pliku `.p12`, haseł ani kluczy API nigdy nie dodawaj do repozytorium.

## Uprawnienia podpisu

Notaryzacja wymaga hardened runtime, a ten blokuje Apple Events, Kalendarz, Lokalizację i Zdjęcia, jeśli podpis ich nie
wymienia. Wymienia je `Support/autoMate.entitlements`. Pełny dysk, Dostępność, powiadomienia i Bluetooth nie mają tam swoich
wpisów: zgody na nie daje użytkownik.

## Każde wydanie

Wszystkie kroki wykonuj w jednym oknie Terminala, bo korzystają z tych samych zmiennych.

### 1. Wersja i świeży klon

Podnieś obie wersje w `Support/Info.plist`, zrób commit i wypchnij `main`. Buduj ze świeżego klonu **poza OneDrive**: OneDrive
dodaje plikom atrybuty, które psują podpis, a pliki trzymane tylko w chmurze mogą się nie wczytać.

```bash
V=0.1.8
W=$(mktemp -d) && cd "$W"
gh repo clone usenetj23/autoMate-dev src
cd src
grep -A1 -E "CFBundle(ShortVersionString|Version)" Support/Info.plist
swift test --scratch-path "$W/build"
```

Testy na prawdziwych eksportach Hazela są w świeżym klonie pomijane, bo ich pliki, `Tests/AutoMateHazelImportTests/Fixtures`, są
celowo poza gitem. Żeby sprawdzić wszystko, skopiuj ten katalog do `src` przed testami i nie dodawaj go do gita. Każdy nieudany
test wstrzymuje wydanie.

### 2. Zbuduj i podpisz

Podaj katalog docelowy: bez niego skrypt nadpisuje `/Applications/autoMate.app`. Domyślna konfiguracja to `debug`, dlatego
`CONFIGURATION=release` jest konieczne.

```bash
AUTOMATE_SCRATCH="$W/build" CONFIGURATION=release CODESIGN_IDENTITY=- Support/build-app.sh "$W/autoMate.app"
ENT="$W/src/Support/autoMate.entitlements"
cd "$W"
ls autoMate.app/Contents/Resources/Metadata.appintents
strip -S -x autoMate.app/Contents/MacOS/automate
xattr -cr autoMate.app
codesign --force --options runtime --timestamp --entitlements "$ENT" --identifier pl.automate.daemon --sign "Developer ID Application" autoMate.app
codesign --verify --strict --verbose=2 autoMate.app
codesign -dvv autoMate.app 2>&1 | grep -E "Identifier|flags|Authority|Timestamp"
```

Ostrzeżenie skryptu o podpisie ad-hoc jest tu w porządku, bo następne polecenia go zastępują. Ostatnie polecenie musi pokazać
`flags=0x10000(runtime)`, `Authority=Developer ID Application`, `Timestamp` i identyfikator z tabeli. `strip` usuwa symbole
debugowania, w których mogą być ścieżki z nazwą użytkownika; ma być przed podpisem.

### 3. Notaryzacja

```bash
ditto -c -k --sequesterRsrc --keepParent autoMate.app submit.zip
xcrun notarytool submit submit.zip --keychain-profile engf-notary-2 --wait
```

Dalej tylko po `status: Accepted`. Przy `Invalid` przeczytaj powody, popraw i zacznij od kroku 2:

```bash
xcrun notarytool log <id zgłoszenia> --keychain-profile engf-notary-2
```

### 4. Dołącz bilet i spakuj od nowa

Biletu nie da się dołączyć do pliku zip, tylko do aplikacji w środku. Dlatego powstaje **nowy** zip; `submit.zip` nie jest dla
użytkowników.

```bash
xcrun stapler staple autoMate.app
xcrun stapler validate autoMate.app
spctl --assess --type execute --verbose=2 autoMate.app
rm submit.zip
ditto -c -k --sequesterRsrc --keepParent autoMate.app "autoMate-$V-macos-arm64.zip"
shasum -a 256 "autoMate-$V-macos-arm64.zip" | tee "autoMate-$V-macos-arm64.zip.sha256"
```

`spctl` musi odpowiedzieć `accepted` i `source=Notarized Developer ID`. Po podpisaniu niczego w aplikacji nie zmieniaj: każda
zmiana unieważnia podpis i bilet.

### 5. Sprawdź aplikację

Rozpakuj nowy zip na Macu, na którym autoMate nigdy nie działał, po pobraniu go przeglądarką albo przesłaniu przez AirDrop, żeby
macOS uznał go za pobrany. Ma się otworzyć po zwykłym pytaniu o plik z Internetu, bez polecenia `xattr`. Potem sprawdź to, co
mógłby zablokować hardened runtime:

- akcja AppleScript i skrypt w warunku reguły (Automatyzacja);
- wyzwalacze kalendarza, miejsca, wschodu słońca i nazwy Wi-Fi (Kalendarz, Lokalizacja);
- import do Zdjęć, Bluetooth, wyzwalacz „Wiadomość” (Pełny dostęp do dysku), wyzwalacze okien (Dostępność);
- powiadomienia, „Przeczytaj na głos”, akcje autoMate w Skrótach i start przy logowaniu.

Gdy coś nie działa, poszukaj brakującego wpisu w uprawnieniach podpisu:

```bash
log show --last 5m --predicate 'process == "tccd" AND eventMessage CONTAINS "entitlement"'
```

### 6. Opublikuj

Publiczne `usenetj23/autoMate` ma własną historię: każde wydanie to jeden commit z plikami z `autoMate-dev`, bez notatek roboczych
(pomija je `export-ignore` w `.gitattributes`). Nie wypychaj tam gałęzi z `-dev`.

```bash
gh repo clone usenetj23/autoMate "$W/public"
find "$W/public" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
git -C "$W/src" archive HEAD | tar -x -C "$W/public"
cd "$W/public"
git add -A
git commit -m "autoMate $V"
git tag "v$V"
git push origin main "v$V"
cd "$W"
gh release create "v$V" "autoMate-$V-macos-arm64.zip" "autoMate-$V-macos-arm64.zip.sha256" -R usenetj23/autoMate --title "autoMate $V" --notes-file <opis.md>
```

Aplikacja po notaryzacji działa na każdym
Macu z Apple Silicon i macOS 14 lub nowszym, bez względu na to, jak tam trafi.

## Przy pierwszym znotaryzowanym wydaniu

- **macOS raz poprosi ponownie o wszystkie zgody.** Wiąże je z podpisem, a ten zmienia się z „autoMate Local Signing” na
  Developer ID. Kolejne wydania zachowają zgody. Jeśli przełącznik w Ustawieniach systemowych jest włączony, a aplikacja go nie
  widzi, usuń wpis i dodaj go ponownie albo wykonaj `tccutil reset All pl.automate.daemon`. macOS może też raz zapytać o klucz AI
  zapisany w Pęku kluczy. Napisz o tym w opisie wydania.
- Po podmianie aplikacji uruchom demona ponownie: `launchctl kickstart -k gui/$(id -u)/pl.automate.daemon`.
- W opisie wydania pomiń `xattr -dr com.apple.quarantine` i „Podpis lokalny, bez notaryzacji”.
- Do pracy na co dzień `build-app.sh` nadal podpisuje lokalną tożsamością. Dla macOS to inny program niż wydanie, więc
  przechodzenie między nimi na jednym Macu znów wywoła prośby o zgody.

## Problemy

| Objaw | Przyczyna |
|---|---|
| `resource fork, Finder information, or similar detritus not allowed` | atrybuty z OneDrive lub Findera: `xattr -cr` i praca poza synchronizowanym folderem |
| `The timestamp service is not available` | brak drogi do `timestamp.apple.com`: zapora albo filtr DNS blokujący nazwy Apple |
| `notarytool` wisi lub nie znajduje serwera | to samo, dla usługi notaryzacji Apple i jej serwerów wysyłki |
| `Invalid`: brak hardened runtime lub znacznika czasu | pominięte `--options runtime` albo `--timestamp` |
| `stapler`, błąd 65 | aplikację podpisano lub zmieniono po wysłaniu: powtórz od kroku 3 |
| `source=Unnotarized Developer ID` | podpisana, ale jeszcze bez notaryzacji; normalne przed krokiem 3 (`syspolicy_check` też wtedy odmawia) |
| `errSecInternalComponent` | Pęk kluczy jest zablokowany albo odmówił klucza: uruchom polecenie w Terminalu na tym Macu i wybierz „Zawsze pozwalaj” |

Apple: [Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution),
[Customizing the notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).
