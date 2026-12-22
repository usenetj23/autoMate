import AutoMateCore
import Foundation

/// Opis typu wyzwalacza w ekranie „dodaj”: kafelek z nazwą, przykładem i symbolem SF.
public struct TriggerKindInfo: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let example: String
    public let symbol: String
    public let isAvailable: Bool

    private init(_ id: String, _ title: String, _ example: String, _ symbol: String) {
        self.id = id
        self.title = title
        self.example = example
        self.symbol = symbol
        self.isAvailable = true   // wszystkie typy są obsługiwane; pole zostaje dla kafelków „wkrótce” przy przyszłych typach
    }

    /// Wszystkie typy (dziś 41), posortowane po polsku, w kolejności alfabetycznej polskich nazw.
    public static let all: [TriggerKindInfo] = unsorted.sorted {
        $0.title.compare($1.title, locale: Locale(identifier: "pl_PL")) == .orderedAscending
    }

    private static let unsorted: [TriggerKindInfo] = [
        TriggerKindInfo("app", L("Aplikacja"), L("Po uruchomieniu Xcode włącz skrót „Programowanie”"), "app.badge"),
        TriggerKindInfo("audio", L("Audio"), L("Gdy zacznie grać dźwięk, przyciemnij światło"), "speaker.wave.2"),
        TriggerKindInfo("screenLock", L("Blokada ekranu"), L("Po zablokowaniu ekranu wstrzymaj muzykę"), "lock"),
        TriggerKindInfo("time", L("Czas"), L("Codziennie o 8:00 uruchom poranny skrót"), "clock"),
        TriggerKindInfo("messageReceived", L("Wiadomość (SMS, iMessage)"), L("Gdy przyjdzie SMS od Ani, przeczytaj go na głos"), "message"),
        TriggerKindInfo("engf", L("eNGF: zapora"), L("Gdy ochrona się wyłączy, pokaż powiadomienie"), "shield.lefthalf.filled"),
        TriggerKindInfo("volume", L("Dyski i wolumeny"), L("Po podłączeniu dysku zewnętrznego uruchom kopię zapasową"), "externaldrive"),
        TriggerKindInfo("calendar", L("Kalendarz"), L("5 minut przed spotkaniem wycisz powiadomienia"), "calendar"),
        TriggerKindInfo("reminder", L("Przypomnienie"), L("Gdy ukończysz na iPhonie przypomnienie z listy Zakupy, uruchom skrót"), "checklist"),
        TriggerKindInfo("clipboard", L("Schowek"), L("Gdy skopiujesz link na iPhonie, otwórz go na Macu"), "doc.on.clipboard"),
        TriggerKindInfo("camera", L("Kamera"), L("Gdy włączy się kamera, zapal lampkę „na antenie”"), "camera"),
        TriggerKindInfo("lid", L("Klapa"), L("Po zamknięciu klapy zapisz stan pracy"), "laptopcomputer"),
        TriggerKindInfo("lan", L("LAN"), L("Po podłączeniu kabla przełącz profil sieciowy"), "cable.connector"),
        TriggerKindInfo("session", L("Logowanie / wylogowanie"), L("Po zalogowaniu otwórz aplikacje startowe"), "person.crop.circle"),
        TriggerKindInfo("monitor", L("Monitor"), L("Po podłączeniu monitora zmień układ okien"), "display"),
        TriggerKindInfo("window", L("Okno"), L("Gdy tytuł okna zawiera „ssh”, pokaż przypomnienie"), "macwindow"),
        TriggerKindInfo("hotkey", L("Skrót klawiszowy"), L("Po naciśnięciu ⌃⌥⌘K uruchom skrót"), "keyboard"),
        TriggerKindInfo("focus", L("Tryb skupienia"), L("Po włączeniu trybu Praca zmień tapetę"), "moon"),
        TriggerKindInfo("bluetooth", L("Urządzenia"), L("Po podłączeniu słuchawek ustaw głośność"), "headphones"),
        TriggerKindInfo("usb", L("USB"), L("Po podłączeniu urządzenia USB włącz skrót „Stanowisko”"), "cable.connector.horizontal"),
        TriggerKindInfo("sleepWake", L("Uśpienie / wybudzenie"), L("Po wybudzeniu wznów synchronizację"), "powersleep"),
        TriggerKindInfo("vpn", L("VPN"), L("Po połączeniu z VPN firmowym otwórz intranet"), "network.badge.shield.half.filled"),
        TriggerKindInfo("wifi", L("Wi-Fi"), L("W sieci domowej włącz tryb domowy"), "wifi"),
        TriggerKindInfo("sun", L("Wschód / zachód słońca"), L("Po zachodzie słońca włącz ciemny motyw"), "sunset"),
        TriggerKindInfo("appearance", L("Wygląd"), L("Po przełączeniu na ciemny zmień podświetlenie"), "circle.lefthalf.filled"),
        TriggerKindInfo("power", L("Zasilanie"), L("Gdy bateria spadnie poniżej 20%, włącz oszczędzanie"), "battery.25"),
        TriggerKindInfo("folder", L("Zawartość folderu"), L("Gdy do folderu Pobrane trafi plik, posortuj go"), "folder"),
        TriggerKindInfo("music", L("Muzyka"), L("Gdy zacznie grać utwór z gatunku „Jazz”, przyciemnij światło"), "music.note"),
        TriggerKindInfo("activity", L("Użytkownik i ekrany"), L("Po przełączeniu na innego użytkownika wstrzymaj synchronizację"), "person.2"),
        TriggerKindInfo("mouse", L("Mysz"), L("Po kliknięciu środkowym przyciskiem uruchom skrót"), "computermouse"),
        TriggerKindInfo("capture", L("Kamera lub mikrofon"), L("Gdy kamera lub mikrofon jest w użyciu, włącz „Nie przeszkadzać”"), "video"),
        TriggerKindInfo("network", L("Połączenie z internetem"), L("Po utracie internetu pokaż powiadomienie"), "globe"),
        TriggerKindInfo("idle", L("Bezczynność i powrót"), L("Po 10 minutach bezczynności zablokuj ekran"), "hourglass"),
        TriggerKindInfo("displayCount", L("Liczba monitorów"), L("Gdy podłączone są co najmniej dwa monitory, ułóż okna"), "rectangle.on.rectangle"),
        TriggerKindInfo("audioOutput", L("Wyjście audio"), L("Po podłączeniu słuchawek ustaw głośność"), "hifispeaker"),
        TriggerKindInfo("intermezzo", L("Intermezzo: przerwa i czuwanie"), L("Gdy zacznie się przerwa w Intermezzo, wstrzymaj muzykę"), "cup.and.saucer"),
        TriggerKindInfo("bleNearby", L("Bluetooth w zasięgu"), L("Gdy znacznik pojawi się w pobliżu, odblokuj biurko"), "dot.radiowaves.left.and.right"),
        TriggerKindInfo("fileContent", L("Treść pliku"), L("Gdy w pliku logu pojawi się „ERROR”, pokaż powiadomienie"), "doc.text.magnifyingglass"),
        TriggerKindInfo("place", L("Miejsce"), L("Gdy dojedziesz do biura, włącz tryb pracy"), "mappin.and.ellipse"),
        TriggerKindInfo("resource", L("Wolna pamięć i dysk"), L("Gdy zostanie mało miejsca na dysku, opróżnij Pobrane"), "internaldrive"),
        TriggerKindInfo("pressure", L("Obciążenie systemu"), L("Gdy Mac się przegrzewa, zamknij ciężkie aplikacje"), "thermometer.medium"),
    ]

    /// Polska nazwa typu po identyfikatorze (`Trigger.kind.typeName`).
    public static func title(forTypeName typeName: String) -> String {
        all.first { $0.id == typeName }?.title ?? typeName
    }
}
