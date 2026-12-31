import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation

extension Trigger {
    /// Skróty użyte w akcji domyślnej i akcjach zdarzeń (w stałej kolejności).
    var referencedShortcuts: [ShortcutRef] {
        let actions = [defaultAction].compactMap { $0 } + TriggerEvent.allCases.compactMap { eventActions[$0] }
        return actions.compactMap(\.shortcut)
    }

    /// Wyzwalacz z domyślnymi wartościami formularza dla typu z kafelka; `nil` dla typów jeszcze
    /// nieobsługiwanych. Nazwa to polska nazwa typu, w razie konfliktu z numerem.
    public static func newDraft(kindID: String, existingNames: Set<String>) -> Trigger? {
        let kind: TriggerKind
        var events: Set<TriggerEvent>?
        switch kindID {
        case "vpn": kind = .vpn(services: [])
        case "calendar": kind = .calendar(CalendarTriggerSpec(calendars: []))
        case "app": kind = .app(apps: [], delay: .zero)
        case "power":
            kind = .power(batteryThreshold: nil)
            // Zdarzenia baterii wymagają progu, więc nie są domyślnie zaznaczone.
            events = [.acAdapterConnected, .acAdapterDisconnected]
        case "bluetooth": kind = .bluetooth(devices: [])
        case "window": kind = .window(app: nil, title: TextPattern(mode: .contains, value: ""))
        case "sleepWake": kind = .sleepWake
        case "screenLock": kind = .screenLock
        case "session": kind = .session
        case "lid": kind = .lid
        case "appearance": kind = .appearance
        case "monitor": kind = .monitor(displays: [])
        case "time": kind = .time(TimeSchedule(unit: .daily, hour: 8, minute: 0))
        case "wifi": kind = .wifi(networks: [])
        case "lan": kind = .lan
        case "focus": kind = .focus
        case "sun": kind = .sun(SunSpec(event: .sunset))
        case "usb": kind = .usb(devices: [])
        case "volume": kind = .volume(volumes: [])
        case "engf": kind = .engf
        case "messageReceived": kind = .messageReceived(MessageSpec())
        case "reminder": kind = .reminder(ReminderSpec())
        case "clipboard": kind = .clipboard(ClipboardSpec(ignoredApps: ClipboardSpec.defaultIgnoredApps))
        case "camera": kind = .camera(cameras: [])
        case "audio":
            kind = .audio(minPlaying: .seconds(5))
            events = [.startPlaying, .stopPlaying]
        case "folder": kind = .folder(path: "")
        case "hotkey": kind = .hotkey(HotKey(keyCode: -1, modifiers: 0, label: ""))
        case "music": kind = .music(MusicSpec(field: .title, pattern: TextPattern(mode: .contains, value: "")))
        case "activity": kind = .activity
        case "mouse": kind = .mouse(MouseMatch(button: 2))
        case "capture": kind = .capture(.either)
        case "network": kind = .network(.internet)
        case "idle": kind = .idle(threshold: .seconds(600))
        case "displayCount": kind = .displayCount(minimum: 2)
        case "audioOutput": kind = .audioOutput(AudioOutputSpec(kind: .headphones))
        case "pressure": kind = .pressure(PressureSpec(metric: .thermal, level: 2))
        case "resource": kind = .resource(ResourceSpec(metric: .freeDisk, threshold: 20))
        case "intermezzo": kind = .intermezzo
        case "bleNearby": kind = .bleNearby(BLENearbyMatch(namePart: ""))
        case "fileContent": kind = .fileContent(path: "", pattern: TextPattern(mode: .contains, value: ""))
        case "place": kind = .place(PlaceRegion(latitude: 0, longitude: 0, radius: 200))
        default: return nil
        }
        let base = TriggerKindInfo.title(forTypeName: kindID)
        var name = base
        var suffix = 2
        while existingNames.contains(name) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        return Trigger(
            name: name, enabled: true, runWhenLocked: true, cooldown: .zero, kind: kind,
            events: events ?? kind.allowedEvents, includeDetail: true)
    }
}

extension TriggerKind {
    /// Zdarzenia dopuszczalne w stałej kolejności przełącznika.
    public var orderedEvents: [TriggerEvent] { TriggerEvent.allCases.filter(allowedEvents.contains) }

    /// Co trafia do skrótu jako szczegół (druga linia wejścia).
    public var detailDescription: String {
        switch self {
        case .vpn: L("nazwa VPN")
        case .calendar: L("tytuł wydarzenia")
        case .app: L("bundle id aplikacji")
        case .power: L("źródło zasilania lub poziom baterii")
        case .bluetooth: L("nazwa urządzenia")
        case .window: L("tytuł okna")
        case .monitor: L("nazwa monitora")
        case .wifi: L("nazwa sieci (SSID)")
        case .usb: L("nazwa urządzenia")
        case .volume: L("nazwa wolumenu")
        case .engf: L("nazwa profilu (przy zmianie profilu)")
        case .messageReceived: L("treść wiadomości (nadawca jest dostępny jako {item})")
        case .reminder: L("tytuł przypomnienia (lista jest dostępna jako {item})")
        case .clipboard(let spec): spec.includeText
            ? L("skopiowana treść (aplikacja jest dostępna jako {item})") : L("rodzaj danych (aplikacja jest dostępna jako {item})")
        case .camera: L("nazwa kamery")
        case .folder: L("pełna ścieżka pliku")
        case .music: L("tytuł i wykonawca utworu")
        case .audioOutput: L("nazwa urządzenia wyjścia")
        case .displayCount: L("liczba podłączonych monitorów")
        case .pressure: L("bieżący poziom obciążenia")
        case .resource: L("bieżąca wartość (procent albo GB)")
        case .sleepWake, .screenLock, .session, .lid, .appearance, .time, .lan, .focus, .sun, .audio, .hotkey,
             .activity, .mouse, .capture, .network, .idle, .place, .fileContent, .bleNearby, .intermezzo:
            L("brak (wystarczy słowo zdarzenia)")
        }
    }

    /// Czy do skrótu może trafić szczegół (druga linia wejścia).
    public var hasDetail: Bool {
        switch self {
        case .sleepWake, .screenLock, .session, .lid, .appearance, .time, .lan, .focus, .sun, .audio, .hotkey,
             .activity, .mouse, .capture, .network, .idle, .place, .fileContent, .bleNearby, .intermezzo: false
        default: true
        }
    }

    /// Zdanie pod nagłówkiem formularza.
    public var summary: String {
        switch self {
        case .vpn: L("Uruchamia skrót, gdy któryś z zaznaczonych VPN-ów połączy się lub rozłączy. Każdy VPN działa osobno.")
        case .calendar: L("Uruchamia skrót na początku lub końcu pasujących wydarzeń. Kliknij wpis, żeby wziąć jego tytuł jako wzorzec.")
        case .app: L("Uruchamia skrót, gdy zaznaczona aplikacja zostanie uruchomiona, zamknięta albo przejdzie na wierzch.")
        case .power: L("Uruchamia skrót przy podłączeniu lub odłączeniu zasilacza albo po przekroczeniu progu baterii.")
        case .bluetooth: L("Uruchamia skrót, gdy zaznaczone urządzenie połączy się lub rozłączy.")
        case .window: L("Uruchamia skrót, gdy tytuł okna na wierzchu zacznie lub przestanie pasować do wzorca.")
        case .sleepWake: L("Uruchamia skrót przy uśpieniu i po wybudzeniu Maca. Przy uśpieniu skrót ma tylko chwilę na wykonanie.")
        case .screenLock: L("Uruchamia skrót po zablokowaniu i po odblokowaniu ekranu.")
        case .session: L("Uruchamia skrót po zalogowaniu albo przy wylogowaniu, restarcie i wyłączeniu (system ich nie rozróżnia).")
        case .lid: L("Uruchamia skrót po otwarciu i po zamknięciu klapy.")
        case .appearance: L("Uruchamia skrót po przełączeniu między jasnym a ciemnym wyglądem.")
        case .monitor: L("Uruchamia skrót, gdy zaznaczony monitor zostanie podłączony lub odłączony. Bez zaznaczenia: dowolny.")
        case .time: L("Uruchamia skrót o wskazanych porach. Przegapionej pory (Mac spał) nie nadrabia, chyba że włączysz „Nie pomijaj”.")
        case .wifi: L("Uruchamia skrót po połączeniu z siecią Wi-Fi albo po rozłączeniu z niej. Bez zaznaczenia: dowolna sieć. Nazwy sieci wymagają zgody na lokalizację.")
        case .lan: L("Uruchamia skrót po podłączeniu kabla sieciowego albo po jego odłączeniu.")
        case .focus: L("Uruchamia skrót po włączeniu i po wyłączeniu dowolnego trybu skupienia. Stan system sprawdza co kilkanaście sekund.")
        case .sun: L("Uruchamia skrót o wschodzie albo zachodzie słońca, z przesunięciem. Wymaga zgody na lokalizację.")
        case .usb: L("Uruchamia skrót po podłączeniu lub odłączeniu urządzenia USB. Bez zaznaczenia: dowolne (huby i urządzenia wbudowane są pomijane).")
        case .messageReceived: L("Uruchamia skrót, gdy nadejdzie SMS lub iMessage od wskazanych nadawców. Do skrótu trafia treść wiadomości, a nadawca jest dostępny jako {item}. Wymaga Pełnego dostępu do dysku (autoMate czyta lokalną bazę Wiadomości). Treść nie jest zapisywana w historii uruchomień ani w logach.")
        case .reminder: L("Uruchamia skrót, gdy nadejdzie termin przypomnienia albo gdy zostanie ukończone, także na iPhonie (po synchronizacji iCloud). Do skrótu trafia tytuł, a nazwa listy jest dostępna jako {item}. Uśpiony Mac reaguje po wybudzeniu.")
        case .clipboard: L("Uruchamia skrót po skopiowaniu czegoś, także na iPhonie (wspólny schowek). Seria szybkich kopii to jedno uruchomienie. Kopie zrobione w trakcie akcji i do 3 sekund po niej są pomijane, żeby skrót zmieniający schowek nie uruchamiał sam siebie. Zmiana jest sprawdzana co sekundę, tylko gdy istnieje taki wyzwalacz.")
        case .engf: L("Uruchamia skrót, gdy w zaporze eNGF włączy się lub wyłączy ochrona albo blokada ruchu (Lockdown), zmieni się profil lub pojawi się nowe ustalenie. Wymaga w eNGF: Ustawienia, Prywatność i dane, dostęp dla engfctl. Stan jest czytany co 10 sekund, tylko gdy istnieje taki wyzwalacz.")
        case .volume: L("Uruchamia skrót po zamontowaniu lub odłączeniu dysku zewnętrznego albo wolumenu sieciowego. Bez zaznaczenia: dowolny.")
        case .audio: L("Uruchamia skrót, gdy zacznie lub przestanie grać dźwięk albo gdy ktoś zacznie lub skończy nagrywać mikrofonem.")
        case .camera: L("Uruchamia skrót, gdy kamera zostanie włączona lub wyłączona przez aplikację. Bez zaznaczenia: dowolna.")
        case .folder: L("Uruchamia skrót, gdy w folderze pojawi się, zmieni lub zniknie plik. Każda zmiana to osobne uruchomienie; do skrótu trafia pełna ścieżka pliku. Można też wskazać pojedynczy plik.")
        case .hotkey: L("Uruchamia skrót po naciśnięciu globalnego skrótu klawiszowego. Skrót zajęty przez inną aplikację nie zadziała.")
        case .music: L("Uruchamia skrót, gdy zacznie grać utwór pasujący do wzorca, i gdy przestanie. Działa z Apple Music i Spotify.")
        case .activity: L("Uruchamia skrót po przełączeniu użytkownika (odejście i powrót), przełączeniu Space oraz wygaszeniu i wybudzeniu ekranów.")
        case .mouse: L("Uruchamia skrót po kliknięciu wybranym przyciskiem myszy (z wybranymi klawiszami modyfikującymi). Położenie kliknięcia nie jest zapisywane.")
        case .capture: L("Uruchamia skrót, gdy kamera lub mikrofon zaczyna i przestaje być używany przez jakąś aplikację.")
        case .network: L("Uruchamia skrót, gdy wybrane połączenie (internet, Wi-Fi, Ethernet, komórkowe, pętla zwrotna) staje się dostępne lub znika.")
        case .idle: L("Uruchamia skrót po tylu minutach bez dotykania klawiatury i myszy oraz po powrocie. Powrót wykrywany jest co kilka sekund, tylko w trakcie bezczynności.")
        case .displayCount: L("Uruchamia skrót, gdy liczba podłączonych monitorów osiągnie próg albo spadnie poniżej niego.")
        case .audioOutput: L("Uruchamia skrót, gdy wyjście audio przełączy się na wybrany rodzaj lub urządzenie (np. słuchawki, AirPods) i gdy z niego zniknie.")
        case .intermezzo: L("Uruchamia skrót, gdy w Intermezzo zacznie się lub skończy przerwa albo włączy się lub wyłączy czuwanie. Z Intermezzo ≥ 1.43 z włączoną opcją „Publish the state and events” autoMate czyta jego stan z pliku i powiadomień (bez odpytywania) i obsługuje wszystkie zdarzenia (spotkanie, strefa pracy, skupienie, odejście, VPN, timer, wynik przerwy). Starsze Intermezzo: odczyt z zewnątrz co 2 s, tylko przerwa i czuwanie.")
        case .bleNearby: L("Uruchamia skrót, gdy urządzenie Bluetooth LE o pasującej nazwie pojawi się w zasięgu i gdy zniknie. Skanowanie obciąża baterię, więc działa tylko, gdy istnieje taki wyzwalacz; wiele urządzeń (np. telefony) reklamuje się bez nazwy.")
        case .fileContent: L("Uruchamia skrót, gdy treść pliku zacznie pasować do wzorca albo przestanie. Czytany jest początek pliku (do 1 MiB), dopiero po jego zmianie; plik, którego nie ma, nie pasuje.")
        case .place: L("Uruchamia skrót, gdy Mac wejdzie do okręgu na mapie albo z niego wyjdzie. Wymaga zgody na lokalizację; system sam zgłasza przekroczenie granicy, więc nic nie jest odpytywane.")
        case .resource: L("Uruchamia skrót, gdy wolna pamięć albo wolne miejsce na dysku spadnie poniżej progu, i gdy wróci. Wartości sprawdzane są co minutę, tylko gdy taki wyzwalacz istnieje.")
        case .pressure: L("Uruchamia skrót, gdy stan termiczny albo presja pamięci osiągnie wybrany poziom, i gdy wróci poniżej.")
        }
    }

    public var symbol: String {
        TriggerKindInfo.all.first { $0.id == typeName }?.symbol ?? "bolt"
    }
}

extension TriggerEvent {
    /// Polska nazwa zdarzenia (przełącznik, „ostatnio: …”).
    public var label: String {
        switch self {
        case .protectionOn: L("Ochrona włączona")
        case .protectionOff: L("Ochrona wyłączona")
        case .lockdownOn: L("Blokada ruchu włączona")
        case .lockdownOff: L("Blokada ruchu wyłączona")
        case .profileChanged: L("Zmiana profilu")
        case .findingAdded: L("Nowe ustalenie")
        case .connected: L("Połączenie")
        case .disconnected: L("Rozłączenie")
        case .started: L("Start")
        case .ended: L("Koniec")
        case .launched: L("Uruchomienie")
        case .quit: L("Zamknięcie")
        case .activated: L("Aktywacja")
        case .deactivated: L("Dezaktywacja")
        case .acAdapterConnected: L("Zasilacz podłączony")
        case .acAdapterDisconnected: L("Zasilacz odłączony")
        case .batteryAbove: L("Bateria powyżej")
        case .batteryBelow: L("Bateria poniżej")
        case .matched: L("Pasuje")
        case .unmatched: L("Przestał pasować")
        case .sunrise: L("Wschód słońca")
        case .sunset: L("Zachód słońca")
        case .focusOn: L("Skupienie włączone")
        case .focusOff: L("Skupienie wyłączone")
        case .received: L("Wiadomość odebrana")
        case .due: L("Nadszedł termin")
        case .completed: L("Ukończone")
        case .copied: L("Skopiowano")
        case .on: L("Włączona")
        case .off: L("Wyłączona")
        case .added: L("Dodano plik")
        case .modified: L("Zmieniono plik")
        case .removed: L("Usunięto plik")
        case .startPlaying: L("Początek odtwarzania")
        case .stopPlaying: L("Koniec odtwarzania")
        case .startRecording: L("Początek nagrywania")
        case .stopRecording: L("Koniec nagrywania")
        case .pressed: L("Naciśnięcie")
        case .trackStarted: L("Utwór zaczął grać")
        case .trackStopped: L("Utwór przestał grać")
        case .userAway: L("Odejście od użytkownika")
        case .userReturn: L("Powrót do użytkownika")
        case .spaceChanged: L("Zmiana Space")
        case .screensSleep: L("Ekrany zgasły")
        case .screensWake: L("Ekrany wybudzone")
        case .clicked: L("Kliknięcie")
        case .idle: L("Bezczynność")
        case .returned: L("Powrót")
        case .thresholdReached: L("Próg osiągnięty")
        case .thresholdCleared: L("Próg opuszczony")
        case .breakBegan: L("Przerwa rozpoczęta")
        case .breakFinished: L("Przerwa zakończona")
        case .awakeOn: L("Czuwanie włączone")
        case .awakeOff: L("Czuwanie wyłączone")
        case .breakCompleted: L("Przerwa ukończona")
        case .breakSkipped: L("Przerwa pominięta")
        case .breakPostponed: L("Przerwa odłożona")
        case .timerPaused: L("Timer wstrzymany")
        case .timerResumed: L("Timer wznowiony")
        case .zoneEntered: L("Wejście do strefy pracy")
        case .zoneLeft: L("Wyjście ze strefy pracy")
        case .meetingBegan: L("Spotkanie rozpoczęte")
        case .meetingEnded: L("Spotkanie zakończone")
        case .awayBegan: L("Odejście od komputera")
        case .awayEnded: L("Powrót do komputera")
        case .vpnConnected: L("VPN połączony (wg Intermezzo)")
        case .vpnDisconnected: L("VPN rozłączony (wg Intermezzo)")
        case .inRange: L("W zasięgu")
        case .outOfRange: L("Poza zasięgiem")
        case .arrived: L("Przyjazd")
        case .left: L("Wyjazd")
        case .sleep: L("Uśpienie")
        case .wake: L("Wybudzenie")
        case .locked: L("Zablokowanie")
        case .unlocked: L("Odblokowanie")
        case .login: L("Logowanie")
        case .logout: L("Wylogowanie")
        case .open: L("Otwarcie klapy")
        case .closed: L("Zamknięcie klapy")
        case .light: L("Jasny")
        case .dark: L("Ciemny")
        case .minute: L("Co minuty")
        case .hour: L("Co godziny")
        case .day: L("Codziennie")
        case .week: L("Co tydzień")
        }
    }
}

extension TextPattern.Mode {
    public var label: String {
        switch self {
        case .contains: L("zawiera")
        case .prefix: L("zaczyna się od")
        case .equals: L("jest równy")
        case .regex: "regex"
        }
    }
}

extension VPNKind {
    public var label: String {
        switch self {
        case .l2tp: "L2TP"
        case .ikev2: "IKEv2"
        case .wireguard: "WireGuard"
        case .other: L("inny")
        }
    }
}

extension VPNConnectionState {
    public var label: String {
        switch self {
        case .connected: L("połączony teraz")
        case .connecting: L("łączy się")
        case .disconnecting: L("rozłącza się")
        case .disconnected: L("rozłączony")
        }
    }
}

extension Permission {
    /// Adres panelu prywatności w Ustawieniach systemowych.
    public var settingsURL: URL? {
        let anchor: String
        switch self {
        case .calendars: anchor = "Privacy_Calendars"
        case .reminders: anchor = "Privacy_Reminders"
        case .accessibility: anchor = "Privacy_Accessibility"
        case .bluetooth: anchor = "Privacy_Bluetooth"
        case .location: anchor = "Privacy_LocationServices"
        case .focus: anchor = "Privacy_Focus"
        default: return nil
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
    }

    public var deniedMessage: String {
        switch self {
        case .calendars: L("autoMate nie ma zgody na odczyt kalendarzy, więc lista i podgląd są puste, a wyzwalacz nie zadziała.")
        case .reminders: L("autoMate nie ma zgody na Przypomnienia, więc lista jest pusta, a wyzwalacz nie zadziała.")
        case .accessibility: L("autoMate nie ma zgody na Dostępność, więc nie odczyta tytułów okien i wyzwalacz nie zadziała.")
        case .bluetooth: L("autoMate nie ma zgody na Bluetooth, więc nie zobaczy połączeń urządzeń i wyzwalacz nie zadziała.")
        case .location: L("autoMate nie ma zgody na lokalizację, więc nie pozna nazwy sieci Wi-Fi ani godzin wschodu i zachodu słońca.")
        case .focus: L("autoMate nie ma zgody na status skupienia, więc nie zobaczy trybów skupienia i wyzwalacz nie zadziała.")
        default: L("autoMate nie ma wymaganej zgody.")
        }
    }
}

/// Teksty czasu względem „teraz”: „dziś 17:30”, „jutro 9:00”, „wczoraj 8:15”, inaczej „pt 10:00” (do 6 dni
/// naprzód) lub „3 lis 10:00”.
public enum WhenText {
    private static var locale: Locale { interfaceLocale }

    public static func format(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = date.formatted(Date.FormatStyle(locale: locale, calendar: calendar).hour().minute())
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return L("dziś \(time)")
        case 1: return L("jutro \(time)")
        case -1: return L("wczoraj \(time)")
        case 2...6:
            return "\(date.formatted(Date.FormatStyle(locale: locale, calendar: calendar).weekday(.abbreviated))) \(time)"
        default:
            return "\(date.formatted(Date.FormatStyle(locale: locale, calendar: calendar).day().month(.abbreviated))) \(time)"
        }
    }

    /// „ostatnio: dziś 17:30 · Połączenie”
    public static func lastRun(_ run: TriggerRun, now: Date, calendar: Calendar = .current) -> String {
        L("ostatnio: \(format(run.at, now: now, calendar: calendar)) · \(run.event.label)")
    }

    /// „15 min”, „2 h”, „1 h 30 min”
    public static func duration(from start: Date, to end: Date) -> String {
        let minutes = Int((end.timeIntervalSince(start) / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }
}

extension TriggerRun.Outcome {
    public var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}
