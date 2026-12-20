import Foundation
import Testing
@testable import AutoMateCore

@Suite("StateStore")
struct StateStoreTests {
    @Test("zmiana wartości emituje StateChange ze starą i nową wartością")
    func emitsChange() async {
        let store = StateStore()
        var changes = await store.changes().makeAsyncIterator()

        await store.apply(.set("power.ac", true), source: "power")
        await store.apply(.set("power.ac", false), source: "power")

        let first = await changes.next()
        let second = await changes.next()
        #expect(first?.key == "power.ac")
        #expect(first?.old == nil)
        #expect(first?.new == true)
        #expect(first?.sourceID == "power")
        #expect(second?.old == true)
        #expect(second?.new == false)
    }

    @Test("ta sama wartość nie generuje zdarzenia (dedupe)")
    func dedupes() async {
        let store = StateStore()
        var changes = await store.changes().makeAsyncIterator()

        await store.apply(.set("a", 1), source: "s")
        await store.apply(.set("a", 1), source: "s")   // bez zmiany
        await store.apply(.set("b", 2), source: "s")   // wartownik

        #expect(await changes.next()?.key == "a")
        #expect(await changes.next()?.key == "b")      // gdyby dedupe zawiodło, byłoby tu drugie "a"
    }

    @Test("usunięcie klucza emituje zmianę z new == nil; usunięcie nieistniejącego nie")
    func removal() async {
        let store = StateStore()
        await store.apply(.set("a", 1), source: "s")
        var changes = await store.changes().makeAsyncIterator()

        await store.apply(.remove("missing"), source: "s")
        await store.apply(.remove("a"), source: "s")

        let change = await changes.next()
        #expect(change?.key == "a")
        #expect(change?.old == 1)
        #expect(change?.new == nil)
        #expect(await store.get("a") == nil)
    }

    @Test("zmiany w jednym update'cie są emitowane w kolejności alfabetycznej kluczy")
    func deterministicOrderWithinUpdate() async {
        let store = StateStore()
        var changes = await store.changes().makeAsyncIterator()

        await store.apply(StateUpdate(set: ["c": 3, "a": 1, "b": 2]), source: "s")

        #expect(await changes.next()?.key == "a")
        #expect(await changes.next()?.key == "b")
        #expect(await changes.next()?.key == "c")
    }

    @Test("replace usuwa klucze źródła nieobecne w nowej migawce, nie ruszając cudzych")
    func replaceRemovesStaleOwnedKeys() async {
        let store = StateStore()
        await store.apply(StateUpdate(set: ["a.x": 1, "a.y": 2]), source: "A")
        await store.apply(.set("b.z", 9), source: "B")

        await store.replace(source: "A", with: ["a.x": 5])

        #expect(await store.get("a.x") == 5)
        #expect(await store.get("a.y") == nil)
        #expect(await store.get("b.z") == 9)
    }

    @Test("removeAll(ownedBy:) usuwa tylko klucze danego źródła")
    func removeAllOwnedBy() async {
        let store = StateStore()
        await store.apply(.set("a", 1), source: "A")
        await store.apply(.set("b", 2), source: "B")

        await store.removeAll(ownedBy: "A")

        #expect(await store.get("a") == nil)
        #expect(await store.get("b") == 2)
    }

    @Test("znacznik czasu pochodzi z wstrzykniętego zegara")
    func injectedTimestamp() async {
        let fixed = Date(timeIntervalSince1970: 1_000)
        let store = StateStore(now: { fixed })
        var changes = await store.changes().makeAsyncIterator()

        await store.apply(.set("a", 1), source: "s")

        #expect(await changes.next()?.at == fixed)
    }

    @Test("wielu subskrybentów dostaje te same zmiany")
    func multipleSubscribers() async {
        let store = StateStore()
        var first = await store.changes().makeAsyncIterator()
        var second = await store.changes().makeAsyncIterator()

        await store.apply(.set("a", 1), source: "s")

        #expect(await first.next()?.key == "a")
        #expect(await second.next()?.key == "a")
    }

    @Test("finishChanges kończy strumienie changes() po dostarczeniu zaległych zmian; partie działają dalej")
    func finishChangesEndsStreams() async {
        let store = StateStore()
        let changes = await store.changes()
        var batches = await store.batches().makeAsyncIterator()
        await store.apply(.set("a", 1), source: "s")
        await store.finishChanges()
        await store.apply(.set("a", 2), source: "s")

        var seen: [StateValue?] = []
        for await change in changes { seen.append(change.new) }
        #expect(seen == [.int(1)])
        #expect(await batches.next()?.first?.new == .int(1))
        #expect(await batches.next()?.first?.new == .int(2))
    }

    @Test("changes() po finishChanges daje nowy, działający strumień")
    func changesAfterFinishWork() async {
        let store = StateStore()
        await store.finishChanges()
        var iterator = await store.changes().makeAsyncIterator()
        await store.apply(.set("a", 1), source: "s")
        #expect(await iterator.next()?.new == .int(1))
    }
}
