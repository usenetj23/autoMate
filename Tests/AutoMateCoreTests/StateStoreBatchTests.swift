import Foundation
import Testing
@testable import AutoMateCore

@Suite("StateStore: partie zmian")
struct StateStoreBatchTests {
    @Test("jeden apply z wieloma kluczami to jedna partia, a nie osobne zdarzenia")
    func applyIsOneBatch() async {
        let store = StateStore()
        var batches = await store.batches().makeAsyncIterator()

        await store.apply(StateUpdate(set: ["a": 1, "b": 2]), source: "s")

        let batch = await batches.next()
        #expect(batch?.map(\.key) == ["a", "b"])
    }

    @Test("replace też jest jedną partią, z usunięciami i zapisami razem")
    func replaceIsOneBatch() async {
        let store = StateStore()
        await store.apply(StateUpdate(set: ["old": 1]), source: "s")
        var batches = await store.batches().makeAsyncIterator()

        await store.replace(source: "s", with: ["new": 2])

        let batch = await batches.next()
        #expect(batch?.count == 2)
        #expect(Set(batch?.map(\.key) ?? []) == ["old", "new"])
    }

    @Test("partia bez faktycznych zmian nie jest publikowana")
    func noopBatchNotPublished() async {
        let store = StateStore()
        await store.apply(StateUpdate(set: ["a": 1]), source: "s")
        var batches = await store.batches().makeAsyncIterator()

        await store.apply(StateUpdate(set: ["a": 1]), source: "s")        // bez zmian
        await store.apply(StateUpdate(set: ["b": 2]), source: "s")

        #expect(await batches.next()?.map(\.key) == ["b"])
    }

    @Test("subscribe() zwraca migawkę i strumień atomowo: ani dziur, ani duplikatów")
    func subscribeIsAtomic() async {
        let store = StateStore()
        await store.apply(StateUpdate(set: ["a": 1]), source: "s")

        let (snapshot, stream) = await store.subscribe()
        await store.apply(StateUpdate(set: ["a": 2]), source: "s")

        #expect(snapshot["a"] == 1)
        var batches = stream.makeAsyncIterator()
        let batch = await batches.next()
        #expect(batch?.count == 1)
        #expect(batch?.first?.new == 2)
    }

    @Test("changes() nadal podaje zmiany pojedynczo, w kolejności kluczy")
    func flatChangesStillWork() async {
        let store = StateStore()
        var changes = await store.changes().makeAsyncIterator()

        await store.apply(StateUpdate(set: ["a": 1, "b": 2]), source: "s")

        #expect(await changes.next()?.key == "a")
        #expect(await changes.next()?.key == "b")
    }
}
