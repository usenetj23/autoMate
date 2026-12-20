import Foundation
import Testing
@testable import AutoMateFiles

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
    utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

@Suite struct SystemFileFilterTests {
    @Test func systemJunkIsIgnoredForever() {
        for name in [".DS_Store", ".ds_store", "Icon\r", ".localized", ".fseventsd", ".Spotlight-V100", ".Trashes", ".TemporaryItems",
                     "._zdjecie.jpg", "._", "~$Raport.docx", ".~lock.arkusz.ods#", ".Dokument.pdf.icloud", "plik.ICLOUD", ".AppleDouble"] {
            #expect(SystemFileFilter.classify(name: name) == .ignore, "\(name)")
        }
    }

    @Test func downloadsInProgressAreSkippedForNowNotForever() {
        for name in ["film.mp4.crdownload", "Unconfirmed 123456.crdownload", "plik.zip.part", "obraz.dmg.download", "x.PARTIAL", "a.opdownload", "b.!qB"] {
            #expect(SystemFileFilter.classify(name: name) == .inProgress, "\(name)")
        }
    }

    @Test func ordinaryNamesAreProcessedEvenWhenTheyLookSimilar() {
        for name in ["raport.pdf", "part.txt", "download.txt", "~tylda.txt", ".gitignore", "._", "notatka~", "Zrzut ekranu.png", "a.download.pdf", "partial", ".bashrc"] {
            let expected: FileClassification = name == "._" ? .ignore : .process
            #expect(SystemFileFilter.classify(name: name) == expected, "\(name)")
        }
    }

    @Test func descentSkipsPackagesSymlinksAndJunkFolders() {
        #expect(SystemFileFilter.shouldDescend(into: FileSnapshot(path: "/x/Folder", isDirectory: true)))
        #expect(!SystemFileFilter.shouldDescend(into: FileSnapshot(path: "/x/App.app", isDirectory: true, isPackage: true)))
        #expect(!SystemFileFilter.shouldDescend(into: FileSnapshot(path: "/x/link", isDirectory: true, isSymbolicLink: true)))
        #expect(!SystemFileFilter.shouldDescend(into: FileSnapshot(path: "/x/.Trashes", isDirectory: true)))
        #expect(!SystemFileFilter.shouldDescend(into: FileSnapshot(path: "/x/Safari.dmg.download", isDirectory: true)))   // pakiet pobierania Safari
        #expect(!SystemFileFilter.shouldDescend(into: FileSnapshot(path: "/x/plik.txt", isDirectory: false)))
    }
}

@Suite struct FileReadinessTests {
    private func assess(_ snapshot: FileSnapshot, siblings: Set<String> = []) -> Readiness {
        FileReadiness.assess(snapshot, siblingExists: { siblings.contains($0) })
    }

    @Test func aNormalFileIsReady() {
        #expect(assess(FileSnapshot(path: "/x/a.pdf", size: 10, dateCreated: date(2026, 11, 6))) == .ready)
        #expect(assess(FileSnapshot(path: "/x/Folder", isDirectory: true, size: nil)) == .ready)
    }

    @Test func aFreshEmptyFileIsNotReadyUntilItAges() {
        let now = date(2026, 11, 8)
        func readiness(_ size: Int64, age: TimeInterval) -> Readiness {
            FileReadiness.assess(FileSnapshot(path: "/x/a.dmg", size: size, dateCreated: now.addingTimeInterval(-age), dateModified: now.addingTimeInterval(-age)), now: now, siblingExists: { _ in false })
        }
        #expect(readiness(0, age: 1) == .notReady(.emptyAndFresh))          // pusty plik Zen tuż po utworzeniu
        #expect(readiness(0, age: 29) == .notReady(.emptyAndFresh))
        #expect(readiness(0, age: 31) == .ready)                            // naprawdę pusty, stary plik jest zwykłym plikiem
        #expect(readiness(5, age: 1) == .ready)                             // niepusty nie czeka na wiek
    }

    @Test func aDownloadExtensionMeansNotReady() {
        #expect(assess(FileSnapshot(path: "/x/a.zip.crdownload", size: 100)) == .notReady(.downloadInProgress))
        #expect(assess(FileSnapshot(path: "/x/a.dmg.download", isDirectory: true)) == .notReady(.downloadInProgress))
    }

    @Test func theMarkerCreationDateOf1946MeansACopyInProgress() {
        #expect(FileReadiness.marker == date(1946, 1, 1))
        #expect(assess(FileSnapshot(path: "/x/a", size: 5, dateCreated: date(1946, 1, 1))) == .notReady(.copyInProgress))
        #expect(assess(FileSnapshot(path: "/x/a", size: 5, dateCreated: date(1945, 12, 31, 23, 0))) == .notReady(.copyInProgress))   // strefa lokalna
        #expect(assess(FileSnapshot(path: "/x/a", size: 5, dateCreated: date(1946, 1, 2, 12, 0))) == .ready)                           // ale nie każda stara data
        #expect(assess(FileSnapshot(path: "/x/a", size: 5, dateCreated: date(2001, 1, 1))) == .ready)
        #expect(assess(FileSnapshot(path: "/x/a", size: 5, dateCreated: nil)) == .ready)
    }

    @Test func anEmptyFileNextToAPartialOneIsStillBeingWritten() {
        let empty = FileSnapshot(path: "/x/film.mp4", size: 0)
        #expect(assess(empty, siblings: ["film.mp4.part"]) == .notReady(.emptyWithPartialSibling))
        #expect(assess(empty, siblings: ["film.mp4.crdownload"]) == .notReady(.emptyWithPartialSibling))
        #expect(assess(empty) == .ready)                                                             // pusty plik sam w sobie bywa prawdziwy
        #expect(assess(FileSnapshot(path: "/x/film.mp4", size: 5), siblings: ["film.mp4.part"]) == .ready)   // niepusty: nie czekamy
        #expect(assess(FileSnapshot(path: "/x/Folder", isDirectory: true, size: 0), siblings: ["Folder.part"]) == .ready)
    }
}

@Suite struct FileSettlerTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func settler() -> FileSettler { FileSettler(stableFor: 1) }
    private func file(_ size: Int64 = 100, modified: TimeInterval = 1_000, name: String = "a.pdf") -> FileSnapshot {
        FileSnapshot(path: "/x/\(name)", size: size, dateCreated: Date(timeIntervalSince1970: 1_700_000_000), dateModified: Date(timeIntervalSince1970: modified))
    }
    private func check(_ s: FileSettler, _ snapshot: FileSnapshot, at offset: TimeInterval, siblings: Set<String> = [], dir: FileFingerprint? = nil) -> FileSettler.Decision {
        s.check(snapshot, directoryContent: dir, now: t0.addingTimeInterval(offset), siblingExists: { siblings.contains($0) })
    }

    @Test func aFileMustBeSeenTwiceWithTheSameFingerprintAtLeastASecondApart() {
        let s = settler()
        #expect(check(s, file(), at: 0) == .wait(until: t0.addingTimeInterval(1), reason: .changed))
        #expect(check(s, file(), at: 0.4) == .wait(until: t0.addingTimeInterval(1), reason: .stabilising))
        #expect(check(s, file(), at: 1) == .settled)
        #expect(s.waitingCount == 0)                                                                 // spokojny plik opuszcza poczekalnię
    }

    @Test func anyChangeOfSizeOrModificationTimeRestartsTheWait() {
        let s = settler()
        _ = check(s, file(100), at: 0)
        #expect(check(s, file(200), at: 1) == .wait(until: t0.addingTimeInterval(2), reason: .changed))       // rośnie
        #expect(check(s, file(200, modified: 2_000), at: 2) == .wait(until: t0.addingTimeInterval(3), reason: .changed))   // ten sam rozmiar, inna modyfikacja
        #expect(check(s, file(200, modified: 2_000), at: 3) == .settled)
    }

    @Test func notReadyFilesAreCheckedWithGrowingIntervalsCappedAtAMinute() {
        let s = settler()
        let part = file(0, name: "film.mp4")
        var gaps: [TimeInterval] = []
        for i in 0..<10 {
            if case .wait(let until, let reason) = check(s, part, at: Double(i) * 100, siblings: ["film.mp4.part"]) {
                gaps.append(until.timeIntervalSince(t0.addingTimeInterval(Double(i) * 100)))
                #expect(reason == .notReady(.emptyWithPartialSibling))
            } else { Issue.record("oczekiwano czekania") }
        }
        #expect(gaps == [1, 2, 4, 8, 16, 32, 60, 60, 60, 60])
    }

    @Test func afterAPartialFileFinishesItNeedsOnlyTheNormalStabilisation() {
        let s = settler()
        let name = "film.mp4"
        _ = check(s, file(0, name: name), at: 0, siblings: ["film.mp4.part"])
        _ = check(s, file(0, name: name), at: 1, siblings: ["film.mp4.part"])
        #expect(check(s, file(5_000_000, name: name), at: 3) == .wait(until: t0.addingTimeInterval(4), reason: .changed))
        #expect(check(s, file(5_000_000, name: name), at: 4) == .settled)
        // Licznik prób zerowany: kolejny zapis w toku zaczyna znów od 1 s.
        if case .wait(let until, _) = check(s, file(0, name: name), at: 10, siblings: ["film.mp4.part"]) {
            #expect(until == t0.addingTimeInterval(11))
        }
    }

    @Test func pathsAreIndependentAndForgettingResets() {
        let s = settler()
        _ = check(s, file(name: "a.pdf"), at: 0)
        _ = check(s, file(name: "b.pdf"), at: 0.5)
        #expect(check(s, file(name: "a.pdf"), at: 1) == .settled)
        #expect(check(s, file(name: "b.pdf"), at: 1) == .wait(until: t0.addingTimeInterval(1.5), reason: .stabilising))
        s.forget("/x/b.pdf")
        #expect(check(s, file(name: "b.pdf"), at: 2) == .wait(until: t0.addingTimeInterval(3), reason: .changed))
    }

    @Test func pausingAFolderForgetsEveryWaitUnderIt() {
        let s = settler()
        for path in ["/x/a.pdf", "/x/sub/b.pdf", "/xy/c.pdf"] {
            _ = s.check(FileSnapshot(path: path, size: 1, dateModified: Date(timeIntervalSince1970: 1)), now: t0, siblingExists: { _ in false })
        }
        #expect(s.waitingCount == 3)
        s.forget(underFolder: "/x")
        #expect(s.waitingCount == 1)                                                                 // `/xy` to inny folder, nie podfolder `/x`
        s.removeAll()
        #expect(s.waitingCount == 0)
    }

    @Test func aFolderIsJudgedByItsWholeContentNotItsOwnDate() {
        let s = settler()
        let folder = FileSnapshot(path: "/x/Nowy", isDirectory: true, size: nil, dateModified: Date(timeIntervalSince1970: 1))
        let content1 = FileFingerprint(size: 100, modifiedMicroseconds: 5, entries: 3)
        _ = check(s, folder, at: 0, dir: content1)
        // Data samego folderu się nie zmienia, ale w środku rośnie plik: nadal się zmienia.
        #expect(check(s, folder, at: 1, dir: FileFingerprint(size: 900, modifiedMicroseconds: 9, entries: 3))
                == .wait(until: t0.addingTimeInterval(2), reason: .changed))
        #expect(check(s, folder, at: 2, dir: FileFingerprint(size: 900, modifiedMicroseconds: 9, entries: 3)) == .settled)
    }

    @Test func fingerprintsKeepMicrosecondsAndTheEntryCount() {
        let a = FileFingerprint(snapshot: FileSnapshot(path: "/x", size: 1, dateModified: Date(timeIntervalSince1970: 1.000001)))
        let b = FileFingerprint(snapshot: FileSnapshot(path: "/x", size: 1, dateModified: Date(timeIntervalSince1970: 1.000002)))
        #expect(a != b && a.entries == nil)
        #expect(FileFingerprint(size: 1, modifiedMicroseconds: 1, entries: 2) != FileFingerprint(size: 1, modifiedMicroseconds: 1, entries: 3))
        #expect(FileFingerprint(snapshot: FileSnapshot(path: "/x")).size == 0)                       // nieznany rozmiar i data: stały odcisk
    }
}
