<p align="center">
  <img src="docs/images/icon.png" width="112" height="112" alt="autoMate icon">
</p>

<h1 align="center">autoMate</h1>

<p align="center">
  <strong>Your Mac reacts by itself.</strong><br>
  Triggers that run your shortcuts, and rules that keep your folders in order.
</p>

<p align="center">
  <a href="https://github.com/usenetj23/autoMate/releases/latest">Download</a> |
  <a href="#triggers">Triggers</a> |
  <a href="#file-rules">File rules</a> |
  <a href="#privacy">Privacy</a> |
  <a href="#support">Support</a> |
  <a href="#po-polsku">Po polsku</a>
</p>

<p align="center">
  <img src="docs/images/triggers.png" alt="The main window: triggers in groups on the left, and the Before a meeting trigger with its calendars, title pattern and upcoming events" width="860">
</p>

For macOS 14 or later on Apple Silicon, in **English** and **Polish**.

- **Free, every feature.** Donationware and open source (GPL-3.0): no account, no statistics, no autoMate server. Donations are welcome.
- **More than 30 kinds of triggers**: calendar, VPN, Wi-Fi, devices, battery, time, place, messages and more.
- **File rules with undo**: sort, rename, tag and unpack what lands in a folder, and preview it first.
- **Works with Shortcuts in both directions**: triggers run shortcuts, and shortcuts can ask autoMate about your Mac.
- **Signed and notarised by Apple** since 0.1.8.

## Triggers

<p align="center">
  <img src="docs/images/add-trigger.png" alt="Add a Trigger: the kinds of triggers as cards, each with an example" width="860">
</p>

Choose what to react to and what to do. The shortcut receives the name of the event and, if you like, a detail such as the title of the meeting or the name of the network.

| | |
|---|---|
| **Work** | calendar events, apps, window titles, keyboard shortcuts, mouse buttons, Focus |
| **Network** | VPN, Wi-Fi, LAN, internet connection |
| **Devices** | Bluetooth, Bluetooth in range, USB, disks, displays, audio output |
| **This Mac** | power and battery, sleep, screen lock, login, lid, appearance, load, free memory and disk |
| **Around you** | time, sunrise and sunset, place, idle and return, camera and microphone, sound, music |
| **Files and messages** | a folder or file changes, text appears in a file, an SMS or iMessage arrives |
| **Other apps** | [Intermezzo](https://github.com/usenetj23/Intermezzo) and [eNGF](https://github.com/usenetj23/engf) |

A trigger can run a shortcut, show a notification, read a text aloud on the output you choose, or send a command to Intermezzo or eNGF. Each event can have its own action.

## File rules

<p align="center">
  <img src="docs/images/file-rule.png" alt="A file rule: PDF files that contain the word Invoice are renamed by date, moved to a folder for the year and tagged" width="860">
</p>

- **Conditions** on the name, kind, size, dates, tags, text inside (PDF and OCR too), where a photo was taken, or your own script.
- **Actions**: move, copy, rename, tag, unpack, archive, import to Photos or Music, upload, run a shortcut or a script.
- **Preview** shows what would happen, and a folder in preview mode only records it.
- **Undo** one action or a whole batch from the history.
- **Import from Hazel**, including whole rule libraries.

## With eNGF

eNGF is a firewall for the Mac by the same author. autoMate can react when protection or Lockdown turns on or off, the profile changes or a new finding appears, and it can turn Lockdown on or off, resume protection, set the mode to ask or deny, and switch the profile.

In eNGF, open **Settings, Data** and allow `engfctl` to read. Commands also need the permission to change protection, except turning Lockdown on. autoMate cannot pause protection, allow everything or change rules.

## Menu bar

<p align="center">
  <img src="docs/images/menu.png" alt="The menu bar panel: active triggers, switches for folders with rules, Open, Pause, About and Quit" width="288">
</p>

Pause everything, or turn a single folder off, without opening the window.

## Install

1. Download `autoMate-<version>-macos-arm64.zip` from [Releases](https://github.com/usenetj23/autoMate/releases/latest) and unpack it.
2. Move `autoMate.app` to Applications and open it.
3. Add a trigger. macOS asks for a permission only when a trigger needs it, and **Settings, Permissions** lists them all.

To change the language, open **Settings, General**.

## Privacy

Triggers, rules and history stay on your Mac. autoMate connects to the internet only for what you set up:

- **AI** (off by default): writes or repairs a script with a model on your Mac or the server you enter.
- **Names of photo places** (off by default): rounded coordinates go to Apple.
- **Map** in the Place trigger: Apple Maps draws it.
- **Upload** action: sends files to the address in your rule.
- **Sync** (off by default): copies the settings to a cloud folder you choose.

The text of messages is not kept in the history or the logs.

## Build

Xcode 26 or later. `Support/build-app.sh <path to autoMate.app>` builds the app, and `swift test` runs the tests. The release steps are in [docs/NOTARYZACJA.md](docs/NOTARYZACJA.md) (in Polish).

autoMate uses [Yams](https://github.com/jpsim/Yams) (MIT).

## Support

autoMate is free, and no feature depends on a donation. If it saves you time, you can [support its development](https://github.com/sponsors/usenetj23).

## Licence

Copyright (C) 2026 usenetj23. The code is under the [GNU General Public License, version 3](LICENSE): you may use, change and share it, and a version you share must stay under the same licence, with its source.

The licence does not cover the name autoMate or its icon. Give a changed version its own name and icon.

## Po polsku

**autoMate** sprawia, że Mac reaguje sam: wyzwalacze uruchamiają Twoje skróty, a reguły pilnują porządku w folderach. Działa na macOS 14 lub nowszym z Apple Silicon, po polsku i po angielsku.

- **Ponad 30 rodzajów wyzwalaczy**: kalendarz, VPN, Wi-Fi, urządzenia, bateria, czas, miejsce, wiadomości i inne.
- **Reguły plikowe z cofaniem i podglądem**: sortowanie, zmiana nazw, tagi, rozpakowywanie, import reguł z Hazela.
- **Współpraca z Intermezzo i eNGF**: reakcja na ich stan i wysyłanie poleceń. W eNGF włącz dostęp dla `engfctl` (Ustawienia, Data).
- **Prywatność**: bez konta, statystyk i własnego serwera. Z internetem łączą się tylko funkcje, które sam ustawisz.

**Instalacja**: pobierz zip z [wydań](https://github.com/usenetj23/autoMate/releases/latest), przenieś `autoMate.app` do Aplikacji i otwórz. Język zmienisz w zakładce Ogólne w Ustawieniach.

Program jest darmowy ze wszystkimi funkcjami (donationware), a kod jest na licencji GPL-3.0. Licencja nie obejmuje nazwy ani ikony. Możesz [wesprzeć jego rozwój](https://github.com/sponsors/usenetj23).
