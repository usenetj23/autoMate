#!/usr/bin/env python3
"""Sprawdza tłumaczenia interfejsu.

    Support/strings.py           buduje program, zbiera teksty i sprawdza, czy każdy ma angielskie tłumaczenie
    Support/strings.py --write   to samo, a potem odświeża pl.lproj (klucz = tekst) i usuwa z en.lproj nieużywane klucze

Kluczem jest polski tekst z kodu. Angielskie teksty poprawia się w Support/en.lproj/Localizable.strings.
"""
import json
import pathlib
import plistlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
EN = ROOT / "Support/en.lproj/Localizable.strings"
PL = ROOT / "Support/pl.lproj/Localizable.strings"
SPECIFIER = re.compile(r"%(?:\d+\$)?(?:lld|llu|ld|lf|[duf@])")


def code_keys() -> set[str]:
    with tempfile.TemporaryDirectory() as work:
        out = pathlib.Path(work, "strings")
        out.mkdir()
        flags = ["-emit-localized-strings", "-emit-localized-strings-path", str(out)]
        subprocess.run(["swift", "build", "--scratch-path", f"{work}/build", *[x for f in flags for x in ("-Xswiftc", f)]],
                       cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
        tables = [json.loads(p.read_text()) for p in out.glob("*.stringsdata")]
    own = [t for t in tables if t["source"].startswith(f"{ROOT}/Sources/")]
    return {e["key"] for t in own for entries in t["tables"].values() for e in entries if e["key"]}


def read(path: pathlib.Path) -> dict[str, str]:
    xml = subprocess.run(["plutil", "-convert", "xml1", "-o", "-", str(path)], check=True, capture_output=True).stdout
    return plistlib.loads(xml)


def quoted(text: str) -> str:
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def write(path: pathlib.Path, texts: dict[str, str]) -> None:
    path.write_text("".join(f"{quoted(k)} = {quoted(texts[k])};\n" for k in sorted(texts)), encoding="utf-8")


def main() -> int:
    english = read(EN)
    # Zdania akcji Skrótów z parametrami („Uruchom ${trigger}”) trafiają do metadanych App Intents, nie do danych kompilatora.
    summaries = {k for k in english if "${" in k}
    keys = code_keys() | summaries
    missing = sorted(keys - english.keys())
    stale = sorted(english.keys() - keys)
    wrong = sorted(k for k in keys & english.keys() if sorted(SPECIFIER.findall(k)) != sorted(SPECIFIER.findall(english[k])))
    for title, found in (("Bez tłumaczenia", missing), ("Inne parametry", wrong), ("Nieużywane", stale)):
        for key in found:
            print(f"{title}: {key!r}")
    if "--write" in sys.argv:
        write(EN, {k: v for k, v in english.items() if k in keys})
        write(PL, {k: k for k in keys})
        stale = []
    print(f"Tekstów: {len(keys)}, bez tłumaczenia: {len(missing)}")
    return 1 if missing or wrong or stale else 0


if __name__ == "__main__":
    sys.exit(main())
