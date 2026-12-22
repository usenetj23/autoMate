import AppKit
import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

private final class FakeClipboard: ClipboardProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var change = 7
    private var copy: ClipboardCopy? = ClipboardCopy(kind: .text, text: "stare")
    private var changesDuringRead = 0
    private var asked: [Bool] = []
    private let polled = AsyncStream<Void>.makeStream()

    var textRequests: [Bool] { lock.withLock { asked } }
    func put(_ new: ClipboardCopy?) { lock.withLock { change += 1; copy = new } }
    func changeOnceDuringNextRead() { lock.withLock { changesDuringRead = 1 } }

    func changeCount() -> Int { lock.withLock { change } }
    func current(includingText: Bool) -> ClipboardCopy? {
        lock.withLock {
            asked.append(includingText)
            if changesDuringRead > 0 { changesDuringRead -= 1; change += 1 }
            return copy
        }
    }
}

@Suite("ClipboardSource", .timeLimit(.minutes(1)))
struct ClipboardSourceTests {
    private let clipboard = FakeClipboard()
    private let clock = ManualClock()

    private func started(readsText: Bool = false) async throws -> (ClipboardSource, AsyncStream<StateUpdate>.Iterator) {
        let source = ClipboardSource(provider: clipboard, readsText: readsText, debounce: .zero, clock: clock)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        try await source.start(emit: { continuation.yield($0) })
        return (source, stream.makeAsyncIterator())
    }

    private func last(_ update: StateUpdate?) -> ClipboardCopy? {
        guard case .string(let text)? = update?.values[ClipboardSource.lastKey] else { return nil }
        return ClipboardCopy.decode(text)
    }

    @Test func whatWasAlreadyInTheClipboardIsNotANewCopy() async throws {
        let (source, _) = try await started()
        #expect(await source.snapshot() == ["clipboard.count": .int(0)])
        #expect(clipboard.textRequests.isEmpty)
        await source.stop()
    }

    @Test func aCopyIsPublishedWithoutItsTextUnlessATriggerWantsIt() async throws {
        var (source, updates) = try await started()
        clipboard.put(ClipboardCopy(kind: .text, appID: "a.b", appName: "Notatki", text: "tajne"))
        clock.advance(by: ClipboardSource.interval)
        let update = await updates.next()
        #expect(update?.values[ClipboardSource.countKey] == .int(1))
        #expect(last(update) == ClipboardCopy(kind: .text, appID: "a.b", appName: "Notatki"))
        #expect(clipboard.textRequests == [false])
        await source.stop()
    }

    @Test func textIsTruncatedToTheLimit() async throws {
        var (source, updates) = try await started(readsText: true)
        clipboard.put(ClipboardCopy(kind: .text, text: String(repeating: "x", count: ClipboardSource.maxTextLength + 5)))
        clock.advance(by: ClipboardSource.interval)
        #expect(last(await updates.next())?.text?.count == ClipboardSource.maxTextLength)
        await source.stop()
        #expect(await source.snapshot()[ClipboardSource.lastKey] == nil)
    }

    @Test func ignoredCopiesDoNotRaiseTheCounter() async throws {
        var (source, updates) = try await started()
        clipboard.put(nil)
        clock.advance(by: ClipboardSource.interval)
        while clipboard.textRequests.isEmpty { await Task.yield() }
        clipboard.put(ClipboardCopy(kind: .link))
        while clipboard.textRequests.count < 2 {          // pętla mogła jeszcze nie zasnąć na kolejny odczyt
            clock.advance(by: ClipboardSource.interval)
            await Task.yield()
        }
        let update = await updates.next()
        #expect(update?.values[ClipboardSource.countKey] == .int(1) && last(update)?.kind == .link)
        await source.stop()
    }

    @Test func aChangeDuringTheReadIsReadAgainInsteadOfPublishingAMixture() async throws {
        var (source, updates) = try await started()
        clipboard.changeOnceDuringNextRead()
        clipboard.put(ClipboardCopy(kind: .text))
        while clipboard.textRequests.count < 2 {
            clock.advance(by: ClipboardSource.interval)
            await Task.yield()
        }
        #expect(await updates.next()?.values[ClipboardSource.countKey] == .int(1))
        await source.stop()
    }

    @Test func encodingKeepsTabsInTheTextAndRejectsGarbage() {
        let copy = ClipboardCopy(kind: .file, appID: "a.b", appName: "x\ty", text: "1\t2\n3")
        #expect(ClipboardCopy.decode(copy.encoded) == ClipboardCopy(kind: .file, appID: "a.b", appName: "x y", text: "1\t2\n3"))
        #expect(ClipboardCopy.decode("coś\ta\tb") == nil && ClipboardCopy.decode("text") == nil)
    }
}

/// Prywatny schowek o unikalnej nazwie: testy nie dotykają schowka użytkownika.
@MainActor @Suite struct SystemClipboardProviderTests {
    private func withPasteboard(_ body: (NSPasteboard, SystemClipboardProvider) -> Void) {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        body(pasteboard, SystemClipboardProvider(name: pasteboard.name))
    }

    @Test func markedCopiesAndAnEmptyClipboardAreIgnored() {
        withPasteboard { pasteboard, provider in
            pasteboard.clearContents()
            #expect(provider.current(includingText: true) == nil)
            for marker in SystemClipboardProvider.ignoredTypes {
                pasteboard.clearContents()
                pasteboard.setString("hasło", forType: .string)
                pasteboard.setString("", forType: NSPasteboard.PasteboardType(marker))
                #expect(provider.current(includingText: true) == nil, "\(marker)")
            }
        }
    }

    @Test func textIsReadOnlyOnRequestAndEveryCopyRaisesTheCounter() {
        withPasteboard { pasteboard, provider in
            let before = provider.changeCount()
            pasteboard.clearContents()
            pasteboard.setString("abc", forType: .string)
            #expect(provider.changeCount() > before)
            #expect(provider.current(includingText: false)?.kind == .text)
            #expect(provider.current(includingText: false)?.text == nil)
            #expect(provider.current(includingText: true)?.text == "abc")
        }
    }

    @Test func copiedFilesGiveTheirPaths() {
        withPasteboard { pasteboard, provider in
            pasteboard.clearContents()
            pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/a b.txt") as NSURL, URL(fileURLWithPath: "/tmp/c.txt") as NSURL])
            let copy = provider.current(includingText: true)
            #expect(copy?.kind == .file && copy?.text == "/tmp/a b.txt\n/tmp/c.txt")
        }
    }

    @Test func kindComesFromTheTypes() {
        #expect(SystemClipboardProvider.kind(of: ["public.utf8-plain-text", "public.tiff"]) == .text)
        #expect(SystemClipboardProvider.kind(of: ["public.png", "public.html"]) == .image)
        #expect(SystemClipboardProvider.kind(of: ["public.url", "public.utf8-plain-text"]) == .link)
        #expect(SystemClipboardProvider.kind(of: ["com.example.x"]) == .other)
    }
}
