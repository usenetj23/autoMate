import AutoMateCore
import Foundation

/// Pozostałe akcje z menu Hazela, które nie potrzebują osobnego modelu: komentarz, widoczność rozszerzenia, blokada, archiwum, alias,
/// pokaż w Finderze, import do Muzyki i TV, workflow Automatora, pauza, powiadomienie i „ignoruj”. Wszystkie bez powłoki; żadna nie
/// nadpisuje ani nie kasuje plików (archiwum i alias dostają numer przy kolizji).
public enum SystemAction: Equatable, Sendable, Codable {
    /// Komentarz Findera (zastępuje poprzedni).
    case addComment(String)
    /// Ukryj albo pokaż rozszerzenie nazwy w Finderze.
    case setExtensionHidden(Bool)
    /// Zablokuj albo odblokuj plik (flaga `uchg`).
    case setLocked(Bool)
    /// Spakuj do `<nazwa>.zip` obok pliku (`ditto`); oryginał zostaje.
    case archive
    case showInFinder
    /// Alias Findera w podanym folderze (bez celu: obok pliku).
    case makeAlias(destination: FilePattern?)
    case importToMusic
    case importToTV
    /// Workflow Automatora (`.workflow`) z plikiem jako wejściem.
    case runAutomator(path: String)
    /// Czeka podaną liczbę sekund (1…30) przed następną akcją.
    case pause(seconds: Int)
    /// Powiadomienie systemowe z tokenami wzorca w tytule i treści.
    case notify(title: String, body: String)
    /// Synchronizacja jednokierunkowa do folderu: kopiuje plik (albo folder) i aktualizuje tylko to, co się zmieniło (`rsync -a --update`,
    /// bez `--delete`: nic w miejscu docelowym nie jest kasowane). Oryginał zostaje.
    case syncTo(destination: FilePattern)
    /// Wysyła plik poleceniem `curl -T` na adres https/ftps/sftp; poświadczenia wyłącznie z `~/.netrc` (reguły ich nie zawierają).
    case upload(url: String)
    /// Gdy plik jest folderem: uruchamia reguły folderu na jego zawartości (jak „Run rules on folder contents”).
    case runRulesOnContents
    /// Kończy przetwarzanie pliku: kolejne akcje i reguły go nie obejmą.
    case ignore

    public static let maxPause = 30

    public var kindName: String {
        switch self {
        case .addComment: "addComment"
        case .setExtensionHidden: "setExtensionHidden"
        case .setLocked: "setLocked"
        case .archive: "archive"
        case .showInFinder: "showInFinder"
        case .makeAlias: "makeAlias"
        case .importToMusic: "importToMusic"
        case .importToTV: "importToTV"
        case .runAutomator: "runAutomator"
        case .pause: "pause"
        case .notify: "notify"
        case .ignore: "ignore"
        case .syncTo: "syncTo"
        case .upload: "upload"
        case .runRulesOnContents: "runRulesOnContents"
        }
    }

    public var problem: String? {
        switch self {
        case .addComment(let text):
            return text.count > 2000 ? L("Komentarz jest za długi (najwyżej 2000 znaków).") : nil
        case .makeAlias(let destination):
            return destination?.destinationProblem
        case .runAutomator(let path):
            let p = path.trimmingCharacters(in: .whitespaces)
            return (p.hasPrefix("/") || p.hasPrefix("~/")) && p.hasSuffix(".workflow") ? nil : L("Podaj ścieżkę do pliku .workflow (/… albo ~/…).")
        case .syncTo(let destination):
            return destination.destinationProblem
        case .upload(let url):
            return Self.uploadProblem(url)
        case .pause(let seconds):
            return (1...Self.maxPause).contains(seconds) ? nil : L("Pauza musi trwać od 1 do \(Self.maxPause) s.")
        case .notify(let title, let body):
            if title.trimmingCharacters(in: .whitespaces).isEmpty && body.trimmingCharacters(in: .whitespaces).isEmpty { return L("Podaj tytuł lub treść powiadomienia.") }
            return title.count > 200 || body.count > 500 ? L("Tytuł lub treść powiadomienia jest za długa.") : nil
        default:
            return nil
        }
    }

    static let uploadSchemes: Set<String> = ["https", "ftps", "sftp"]

    /// Adres wysyłki: dozwolone tylko https/ftps/sftp (zwykłe ftp wysłałoby hasło z .netrc jawnym tekstem), bez poświadczeń w adresie (hasła nie mogą trafić do pliku reguł).
    static func uploadProblem(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard let components = URLComponents(string: text), let scheme = components.scheme?.lowercased(), uploadSchemes.contains(scheme),
              let host = components.host, !host.isEmpty else { return L("Podaj adres https://, ftps:// albo sftp:// z nazwą serwera. Zwykłe ftp:// wysyła hasło jawnym tekstem i nie jest obsługiwane.") }
        if components.user != nil || components.password != nil { return L("Adres nie może zawierać nazwy użytkownika ani hasła: użyj pliku ~/.netrc.") }
        if text.contains(where: { $0 == " " || $0 == "\n" || $0 == "\r" }) || text.hasPrefix("-") { return L("Adres jest niepoprawny.") }
        return nil
    }

    /// Czy akcja zmienia sam plik (zablokowany plik jej nie przyjmie).
    public var mutatesFile: Bool {
        switch self {
        case .addComment, .setExtensionHidden: true
        default: false
        }
    }
}
