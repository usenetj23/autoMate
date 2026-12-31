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
| **Work** | calendar events, reminders and the clipboard (both in the 0.1.12 test release), apps, window titles, keyboard shortcuts, mouse buttons, Focus |
| **Network** | VPN, Wi-Fi, LAN, internet connection |
| **Devices** | Bluetooth, Bluetooth in range, USB, disks, displays, audio output |
| **This Mac** | power and battery, sleep, screen lock, login, user switching, Spaces and screens, lid, appearance, load, free memory and disk |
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

## With Intermezzo

[Intermezzo](https://github.com/usenetj23/Intermezzo) reminds you to take breaks. autoMate can react when a break begins, ends, is skipped or postponed, when keep-awake turns on or off, and when Intermezzo sees a meeting, a work zone or that you are away. It can start or skip a break, postpone it, pause or resume the timer, and turn keep-awake or the screen light on or off. Intermezzo needs no permission for this.

## With eNGF

eNGF is a firewall for the Mac by the same author. autoMate can react when protection or Lockdown turns on or off, the profile changes or a new finding appears, and it can turn Lockdown on or off, resume protection, set the mode to ask or deny, and switch the profile.

In eNGF, open **Settings, Privacy & Data** and allow `engfctl` to read. Commands also need the permission to change protection and settings that are not locked, except turning Lockdown on, which always works. autoMate cannot pause protection, allow everything or change rules.

Since eNGF 0.6 a command that loosens protection (Lockdown off, another profile, a less strict mode) opens a question in eNGF and happens only when you press Allow there within a minute. So do not rely on such a trigger while you are away. You can turn the question off in eNGF.

## Menu bar

<p align="center">
  <img src="docs/images/menu.png" alt="The menu bar panel: active triggers, switches for folders with rules, Open, Pause, About and Quit" width="288">
</p>

Pause everything, or turn a single folder off, without opening the window. Every option in the app has an **i** next to it that says what it does and how to set it.

## Install

1. Download `autoMate-<version>.dmg` from [Releases](https://github.com/usenetj23/autoMate/releases/latest) and open it.
2. Drag `autoMate.app` to Applications and open it. The zip in the same release has the same app.
3. Add a trigger. macOS asks for a permission only when a trigger needs it, and **Settings, Permissions** lists them all.

To change the language, open **Settings, General**.

Updates come through Sparkle from 0.1.9 on (install 0.1.9 by hand once). In **Settings, About autoMate** choose: check only when asked, check daily and ask, or install automatically (when autoMate quits). A new version also shows up in the menu bar panel. Every update is signed and checked before it is installed.

## Privacy

Triggers, rules and history stay on your Mac. autoMate connects to the internet only for what you set up:

- **AI** (off by default): writes or repairs a script with a model on your Mac or the server you enter.
- **Names of photo places** (off by default): rounded coordinates go to Apple.
- **Maps** in the Place trigger and the photo-place condition: Apple Maps draws them.
- **Upload** action: sends files to the address in your rule.
- **Sync** (off by default): copies the settings to a cloud folder you choose.
- **Updates**: Sparkle downloads the list of the newest release from GitHub, and the new version only when you update (it asks once whether to check; you can turn it off).

The text of messages and of the clipboard is not kept in the history or the logs. The Clipboard trigger reads what you copied only if you turn that on, and ignores copies a password manager marks as confidential. Not every program marks them, so select yours in the trigger too.

## Build

Xcode 26 or later. `Support/build-app.sh <path to autoMate.app>` builds the app, and `swift test` runs the tests. A build made this way has no update key, so it does not update itself, and it is signed only on your Mac, so macOS may ask for permissions again after a rebuild.

autoMate uses [Yams](https://github.com/jpsim/Yams) (MIT) and [Sparkle](https://sparkle-project.org) (MIT).

## Support

autoMate is free, and no feature depends on a donation. If it saves you time, you can [support its development](https://github.com/sponsors/usenetj23).

## Licence

Copyright (C) 2026 usenetj23. The code is under the [GNU General Public License, version 3](LICENSE): you may use, change and share it, and a version you share must stay under the same licence, with its source.

The licence does not cover the name autoMate or its icon. Give a changed version its own name and icon.

## Po polsku

**autoMate** sprawia, że Mac reaguje sam: wyzwalacze uruchamiają Twoje skróty, a reguły pilnują porządku w folderach. Działa na macOS 14 lub nowszym z Apple Silicon, po polsku i po angielsku.

- **Ponad 30 rodzajów wyzwalaczy**: kalendarz, VPN, Wi-Fi, urządzenia, bateria, czas, miejsce, wiadomości i inne.
- **Reguły plikowe z cofaniem i podglądem**: sortowanie, zmiana nazw, tagi, rozpakowywanie, import reguł z Hazela.
- **Współpraca z Intermezzo i eNGF**: reakcja na ich stan i wysyłanie poleceń. W eNGF włącz dostęp dla `engfctl` (Ustawienia, Prywatność i dane). Od eNGF 0.6 polecenia, które osłabiają ochronę, czekają tam na Twoją zgodę.
- **Prywatność**: bez konta, statystyk i własnego serwera. Z internetem łączą się tylko funkcje, które sam ustawisz.

- **Opisy w aplikacji**: przy każdej opcji jest ikona **i** z opisem, co opcja robi i jak ją ustawić.

**Instalacja**: pobierz plik `.dmg` z [wydań](https://github.com/usenetj23/autoMate/releases/latest), otwórz go, przeciągnij `autoMate.app` do Aplikacji i otwórz. Język zmienisz w zakładce Ogólne w Ustawieniach.

**Aktualizacje** przez Sparkle działają od wersji 0.1.9 (tę jedną zainstaluj ręcznie). W Ustawieniach, w zakładce „O autoMate”, wybierz: sprawdzaj tylko na żądanie, sprawdzaj codziennie i pytaj albo instaluj automatycznie (przy zamknięciu autoMate). Sprawdzanie pobiera z GitHuba tylko listę wydań, a nową wersję dopiero przy aktualizacji; każda aktualizacja jest podpisana i sprawdzana przed instalacją.

**Kompilacja**: `Support/build-app.sh <ścieżka do autoMate.app>`. Taka kompilacja nie ma klucza aktualizacji, więc sama się nie aktualizuje, a po przebudowie macOS może znów pytać o zgody. Korzysta z Yams i Sparkle (licencje MIT).

Program jest darmowy ze wszystkimi funkcjami (donationware), a kod jest na licencji GPL-3.0. Licencja nie obejmuje nazwy ani ikony. Możesz [wesprzeć jego rozwój](https://github.com/sponsors/usenetj23).
