import Foundation
import AutoMateCore
import AutoMateSources

/// Walidacja wyzwalacza zgodna z tym, co egzekwuje `TriggerFile.parse`: GUI nie zapisze pliku,
/// który demon odrzuci. Zwraca komunikaty po polsku (pusta lista = wyzwalacz poprawny).
public enum TriggerValidation {
    public static func problems(_ trigger: Trigger, existingNames: Set<String>) -> [String] {
        var out: [String] = []
        let name = trigger.name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty {
            out.append(L("Nazwa nie może być pusta."))
        } else if existingNames.contains(trigger.name) {
            out.append(L("Nazwa „\(trigger.name)” jest już zajęta."))
        }
        if trigger.events.isEmpty {
            out.append(L("Wybierz co najmniej jedno zdarzenie."))
        }
        if !trigger.events.isSubset(of: trigger.allowedEvents) {
            out.append(L("Wybrano zdarzenia niedozwolone dla tego typu wyzwalacza."))
        }
        if trigger.cooldown < .zero {
            out.append(L("Odstęp między uruchomieniami nie może być ujemny."))
        }
        out += kindProblems(trigger)
        out += actionProblems(trigger)
        return out
    }

    // MARK: - Rodzaj

    private static func kindProblems(_ trigger: Trigger) -> [String] {
        var out: [String] = []
        switch trigger.kind {
        case .vpn(let services):
            if services.isEmpty { out.append(L("Wybierz co najmniej jedno VPN.")) }
        case .calendar(let spec):
            if spec.calendars.isEmpty { out.append(L("Wybierz co najmniej jeden kalendarz.")) }
            if let title = spec.title, let problem = patternProblem(title, label: L("tytułu")) { out.append(problem) }
        case .app(let apps, let delay):
            if apps.isEmpty { out.append(L("Wybierz co najmniej jedną aplikację.")) }
            if delay < .zero { out.append(L("Opóźnienie nie może być ujemne.")) }
        case .power(let threshold):
            if let threshold, !(1...99).contains(threshold) {
                out.append(L("Próg baterii musi mieścić się w zakresie 1…99%."))
            } else if threshold == nil, !trigger.events.isDisjoint(with: [.batteryAbove, .batteryBelow]) {
                out.append(L("Podaj próg baterii (1…99%) dla zdarzeń „powyżej” i „poniżej”."))
            }
        case .bluetooth(let devices):
            if devices.isEmpty { out.append(L("Wybierz co najmniej jedno urządzenie.")) }
        case .window(_, let title):
            if title.value.isEmpty {
                out.append(L("Podaj wzorzec tytułu okna."))
            } else if let problem = patternProblem(title, label: L("tytułu okna")) {
                out.append(problem)
            }
        case .sleepWake, .screenLock, .session, .lid, .appearance, .monitor, .lan, .focus, .wifi, .usb, .volume, .camera, .engf:
            break
        case .messageReceived(let spec):
            if spec.senders.isEmpty, !spec.anySender { out.append(L("Wybierz nadawców albo zaznacz „Każdy nadawca”.")) }
            if let text = spec.text {
                if text.value.isEmpty { out.append(L("Podaj wzorzec treści wiadomości albo go usuń.")) }
                else if let problem = patternProblem(text, label: L("treści wiadomości")) { out.append(problem) }
            }
        case .reminder(let spec):
            if !(0..<1440).contains(spec.dayMinutes) { out.append(L("Niepoprawna pora dla przypomnień bez godziny.")) }
        case .sun(let spec):
            if abs(spec.offsetMinutes) > 720 { out.append(L("Przesunięcie względem słońca nie może przekraczać 12 godzin.")) }
        case .audio(let minPlaying):
            if minPlaying < .zero { out.append(L("Minimalny czas odtwarzania nie może być ujemny.")) }
            if minPlaying > .seconds(3600) { out.append(L("Minimalny czas odtwarzania nie może przekraczać godziny.")) }
        case .folder(let path):
            if !path.hasPrefix("/") { out.append(L("Wybierz folder (ścieżka bezwzględna).")) }
        case .activity, .capture, .network, .audioOutput, .intermezzo, .clipboard:
            break
        case .music(let spec):
            if spec.pattern.value.isEmpty {
                out.append(L("Podaj tekst, który ma zawierać (lub spełniać) pole utworu."))
            } else if let problem = patternProblem(spec.pattern, label: "utworu") {
                out.append(problem)
            }
        case .mouse(let match):
            if !(0...15).contains(match.button) { out.append(L("Numer przycisku myszy musi mieścić się w zakresie 0…15.")) }
            if !(0...15).contains(match.modifiers) { out.append(L("Niepoprawna maska klawiszy modyfikujących.")) }
        case .idle(let threshold):
            if threshold < .seconds(10) || threshold > .seconds(86_400) {
                out.append(L("Czas bezczynności musi mieścić się między 10 sekundami a 24 godzinami."))
            }
        case .displayCount(let minimum):
            if !(1...16).contains(minimum) { out.append(L("Liczba monitorów musi mieścić się w zakresie 1…16.")) }
        case .pressure(let spec):
            if !PressureSpec.levels(spec.metric).contains(spec.level) { out.append(L("Niepoprawny poziom obciążenia dla wybranego wskaźnika.")) }
        case .bleNearby(let match):
            if let problem = match.problem { out.append(problem) }
        case .fileContent(let path, let pattern):
            if !path.hasPrefix("/") { out.append(L("Wybierz plik (ścieżka bezwzględna).")) }
            if pattern.value.isEmpty {
                out.append(L("Podaj tekst, który ma zawierać (lub spełniać) treść pliku."))
            } else if let problem = patternProblem(pattern, label: L("treści pliku")) {
                out.append(problem)
            }
        case .place(let region):
            if let problem = region.problem { out.append(problem) }
        case .resource(let spec):
            if !ResourceSpec.limits(spec.metric).contains(spec.threshold) {
                let r = ResourceSpec.limits(spec.metric)
                out.append(L("Próg musi mieścić się w zakresie \(r.lowerBound)…\(r.upperBound)."))
            }
        case .hotkey(let key):
            if key.modifiers & (HotKey.command | HotKey.control | HotKey.option) == 0 {
                out.append(L("Skrót klawiszowy musi zawierać ⌘, ⌃ albo ⌥."))
            }
            if !(0...127).contains(key.keyCode) || key.label.isEmpty { out.append(L("Nagraj skrót klawiszowy.")) }
        case .time(let schedule):
            if let problem = schedule.problem { out.append(problem) }
        }
        return out
    }

    private static func patternProblem(_ pattern: TextPattern, label: String) -> String? {
        guard pattern.mode == .regex, (try? NSRegularExpression(pattern: pattern.value)) == nil else { return nil }
        return L("Niepoprawne wyrażenie regularne wzorca \(label): „\(pattern.value)”.")
    }

    // MARK: - Akcje

    private static func actionProblems(_ trigger: Trigger) -> [String] {
        var out: [String] = []
        var actions: [TriggerAction] = []
        if let action = trigger.defaultAction { actions.append(action) }
        for (event, action) in trigger.eventActions {
            if trigger.allowedEvents.contains(event) {
                actions.append(action)
            } else {
                out.append(L("Akcja przypisana do zdarzenia niedozwolonego dla tego typu wyzwalacza."))
            }
        }
        for action in actions {
            if action.isEmpty {
                out.append(L("Akcja musi zawierać skrót, powiadomienie, polecenie Intermezzo lub eNGF albo czytanie na głos."))
            }
            if let command = action.engf, EngfCommand.normalize(command) == nil {
                out.append(command.hasPrefix(EngfCommand.profilePrefix) ? L("Podaj nazwę profilu eNGF.") : L("Nieznane polecenie eNGF „\(command)”."))
            }
            if let command = action.intermezzo, IntermezzoCommand.normalize(command) == nil {
                out.append(L("Nieznane polecenie Intermezzo „\(command)”."))
            }
            if let speak = action.speak {
                if speak.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(L("Tekst do przeczytania nie może być pusty.")) }
                if let voice = speak.voice, voice.hasPrefix("-") { out.append(L("Niepoprawna nazwa głosu „\(voice)”.")) }
                if let device = speak.device, device.id.isEmpty { out.append(L("Niepoprawne wyjście audio dla czytania na głos.")) }
            }
            if let name = action.shortcut?.name, name.isEmpty || name.hasPrefix("-") {
                out.append(L("Niepoprawna nazwa skrótu „\(name)” (nie może być pusta ani zaczynać się od „-”)."))
            }
        }
        return out
    }
}
