#!/bin/bash
# Testy całościowe: pełny `swift test` + CLI na prawdziwych plikach i FSEvents (goły plik wykonywalny, katalog tymczasowy).
# Nie dotyka prawdziwej konfiguracji ani zainstalowanej aplikacji. Użycie: Support/regression.sh
set -u
cd "$(dirname "$0")/.."
B="$HOME/Library/Caches/autoMate/.build"
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

echo "== swift test =="
out=$(swift test --scratch-path "$B" 2>&1)
if echo "$out" | grep -q "✘"; then echo "$out" | grep "✘" | head -20; bad "swift test"; else ok "swift test ($(echo "$out" | grep -c '✔ Test run with') zestawów)"; fi

echo "== CLI (release z tego samego drzewa) =="
swift build -c release --scratch-path "$B" >/dev/null 2>&1 || { bad "swift build -c release"; exit 1; }
BIN="$B/release/automate"
T=$(mktemp -d); trap 'rm -rf "$T"; [ -n "${PID:-}" ] && kill "$PID" 2>/dev/null' EXIT
mkdir -p "$T/in" "$T/out"
cat > "$T/config.yaml" <<Y
rules: []
Y
chmod 600 "$T/config.yaml"
cat > "$T/file-rules.yaml" <<Y
version: 1
folders:
  - id: 11111111-1111-1111-1111-111111111111
    path: "$T/in"
    preview_only: false
    rules:
      - id: 22222222-2222-2222-2222-222222222222
        name: "Txt do out"
        match: {all: [{attribute: fileExtension, op: equals, value: "txt"}]}
        actions: [{move: {to: "$T/out", conflict: number}}]
      - id: 33333333-3333-3333-3333-333333333333
        name: "Treść faktura"
        match: {all: [{attribute: contents, op: contains, value: "faktura"}]}
        actions: [{add_tags: ["f"]}]
Y
chmod 600 "$T/file-rules.yaml"

"$BIN" --config "$T/config.yaml" --validate >/dev/null 2>&1 && ok "--validate" || bad "--validate"
v=$("$BIN" --config "$T/config.yaml" --files-validate 2>&1); echo "$v" | grep -q "zablokowanych 0" && ok "--files-validate (brak zablokowanych reguł)" || { echo "$v"; bad "--files-validate"; }
echo hi > "$T/in/a.txt"
"$BIN" --config "$T/config.yaml" --files-plan >/dev/null 2>&1; [ -f "$T/in/a.txt" ] && ok "--files-plan nie rusza plików" || bad "--files-plan ruszył plik"

"$BIN" --config "$T/config.yaml" --verbose >"$T/log" 2>&1 & PID=$!
sleep 4
[ -f "$T/out/a.txt" ] && ok "skan przy starcie przeniósł plik" || bad "skan przy starcie"
echo "x" > "$T/in/b.txt"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -f "$T/out/b.txt" ] && break; sleep 1; done
[ -f "$T/out/b.txt" ] && ok "zdarzenie FSEvents przeniosło plik" || bad "FSEvents"
[ "$(stat -f %Lp "$T/file-history.sqlite" 2>/dev/null)" = "600" ] && ok "dziennik 0600" || bad "dziennik 0600"
kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; PID=""

echo; [ $fail = 0 ] && echo "REGRESJA: OK" || echo "REGRESJA: BŁĘDY"
exit $fail
