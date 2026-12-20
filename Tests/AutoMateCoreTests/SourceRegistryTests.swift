import Foundation
import Testing
@testable import AutoMateCore

@Suite("SourceRegistry", .timeLimit(.minutes(1)))
struct SourceRegistryTests {
    private func makeRegistry(
        _ sources: FakeSource...
    ) async -> (SourceRegistry, StateStore) {
        let store = StateStore()
        let registry = SourceRegistry(store: store)
        for source in sources { await registry.register(source) }
        return (registry, store)
    }

    @Test("źródło startuje dopiero, gdy ktoś zażąda jego klucza")
    func lazyStart() async {
        let fake = FakeSource()
        let (registry, _) = await makeRegistry(fake)
        #expect(fake.startCount == 0)

        await registry.retain(["a.x"])

        #expect(fake.startCount == 1)
    }

    @Test("klucz niepowiązany ze źródłem go nie uruchamia")
    func unrelatedKeyDoesNotStart() async {
        let fake = FakeSource()
        let (registry, _) = await makeRegistry(fake)

        await registry.retain(["other.key"])

        #expect(fake.startCount == 0)
    }

    @Test("wzorzec .* w provides pokrywa konkretny klucz")
    func wildcardProvides() async {
        let fake = FakeSource(provides: ["win.*"], snapshot: [:])
        let (registry, _) = await makeRegistry(fake)

        await registry.retain(["win.title"])

        #expect(fake.startCount == 1)
    }

    @Test("ref-counting: źródło działa, dopóki choć jeden klucz jest zażądany")
    func refCounting() async {
        let fake = FakeSource()
        let (registry, _) = await makeRegistry(fake)

        let first = await registry.retain(["a.x"])
        let second = await registry.retain(["a.x", "a.y"])
        #expect(fake.startCount == 1)                 // brak ponownego startu

        await registry.release(first)
        #expect(fake.stopCount == 0)                  // druga dzierżawa nadal trzyma a.x i a.y

        await registry.release(second)
        #expect(fake.stopCount == 1)
    }

    @Test("podwójne zwolnienie tej samej dzierżawy nie zabiera referencji innego klienta")
    func doubleReleaseDoesNotStealOtherClientsReference() async {
        let fake = FakeSource()
        let (registry, _) = await makeRegistry(fake)
        let mine = await registry.retain(["a.x"])
        let theirs = await registry.retain(["a.x"])

        await registry.release(mine)
        await registry.release(mine)                  // błąd klienta: drugi raz ta sama dzierżawa
        #expect(fake.stopCount == 0)                  // cudza dzierżawa trzyma źródło

        await registry.release(theirs)
        #expect(fake.stopCount == 1)
    }

    @Test("po starcie migawka źródła trafia do store")
    func snapshotAppliedOnStart() async {
        let fake = FakeSource()
        let (registry, store) = await makeRegistry(fake)

        await registry.retain(["a.x"])

        #expect(await store.get("a.x") == 1)
        #expect(await store.get("a.y") == 2)
        #expect(await store.get(.sourceStatus("fake")) == "active")
    }

    @Test("zmiany emitowane przez źródło trafiają do store")
    func emissionsReachStore() async {
        let fake = FakeSource()
        let (registry, store) = await makeRegistry(fake)
        await registry.retain(["a.x"])
        var changes = await store.changes().makeAsyncIterator()

        fake.send(.set("a.x", 42))

        let change = await changes.next()
        #expect(change?.key == "a.x")
        #expect(change?.new == 42)
        #expect(change?.sourceID == "fake")
    }

    @Test("zatrzymanie źródła usuwa jego klucze ze store i ustawia status idle")
    func stopRemovesOwnedState() async {
        let fake = FakeSource()
        let (registry, store) = await makeRegistry(fake)
        let lease = await registry.retain(["a.x"])

        await registry.release(lease)

        #expect(await store.get("a.x") == nil)
        #expect(await store.get("a.y") == nil)
        #expect(await store.get(.sourceStatus("fake")) == "idle")
    }

    @Test("odmowa uprawnienia: status denied, źródło nie działa, kolejny retain ponawia próbę")
    func deniedThenRetry() async {
        let fake = FakeSource()
        fake.startError = .denied(.calendars)
        let (registry, store) = await makeRegistry(fake)

        await registry.retain(["a.x"])
        #expect(await store.get(.sourceStatus("fake")) == "denied:calendars")
        #expect(await store.get("a.x") == nil)

        fake.startError = nil
        await registry.retain(["a.y"])
        #expect(fake.startCount == 1)
        #expect(await store.get(.sourceStatus("fake")) == "active")
    }

    @Test("nieudany start woła stop() źródła, żeby mogło posprzątać po częściowym starcie")
    func failedStartCleansUp() async {
        let fake = FakeSource()
        fake.startError = .unavailable("częściowy start")
        let (registry, _) = await makeRegistry(fake)

        await registry.retain(["a.x"])

        #expect(fake.stopCount == 1)
    }

    @Test("po błędzie startu zwolnienie ostatniego klucza przywraca status idle")
    func statusReturnsToIdleAfterFailedStart() async {
        let fake = FakeSource()
        fake.startError = .denied(.calendars)
        let (registry, store) = await makeRegistry(fake)
        let lease = await registry.retain(["a.x"])
        #expect(await store.get(.sourceStatus("fake")) == "denied:calendars")

        await registry.release(lease)

        #expect(await store.get(.sourceStatus("fake")) == "idle")
    }

    @Test("resync w trakcie release nie zostawia w store kluczy zatrzymanego źródła")
    func resyncRacingWithReleaseLeavesNoGhostKeys() async {
        let fake = FakeSource()
        let (registry, store) = await makeRegistry(fake)
        let lease = await registry.retain(["a.x"])

        let (entered, enteredIn) = AsyncStream<Void>.makeStream()
        let (gate, gateIn) = AsyncStream<Void>.makeStream()
        fake.onSnapshot = {
            enteredIn.yield()
            for await _ in gate { break }
        }

        let resync = Task { await registry.resync() }
        var wait = entered.makeAsyncIterator()
        await wait.next()                                 // resync wisi w snapshot()
        let release = Task { await registry.release(lease) }
        // Daj release szansę wykonać się, gdy resync jest wstrzymany. Bez poprawki release kończy
        // się tu i usuwa klucze, a resync dopisuje je potem z nieaktualnej migawki. Z poprawką
        // release czeka w kolejce za resync, więc yield'y niczego nie zmieniają.
        for _ in 0..<100 { await Task.yield() }
        gateIn.yield()                                    // wznów snapshot()
        await resync.value
        await release.value

        #expect(await store.get("a.x") == nil)
        #expect(await store.get(.sourceStatus("fake")) == "idle")
    }

    @Test("inny błąd startu daje status unavailable z powodem")
    func unavailableStatus() async {
        let fake = FakeSource()
        fake.startError = .unavailable("brak SCDynamicStore")
        let (registry, store) = await makeRegistry(fake)

        await registry.retain(["a.x"])

        #expect(await store.get(.sourceStatus("fake")) == "unavailable:brak SCDynamicStore")
    }

    @Test("resync odczytuje migawkę ponownie i usuwa klucze, które zniknęły")
    func resync() async {
        let fake = FakeSource()
        let (registry, store) = await makeRegistry(fake)
        await registry.retain(["a.x"])

        fake.snapshotState = ["a.x": 5]
        await registry.resync()

        #expect(await store.get("a.x") == 5)
        #expect(await store.get("a.y") == nil)
    }

    @Test("rejestracja źródła po retain uruchamia je od razu")
    func registerAfterRetain() async {
        let store = StateStore()
        let registry = SourceRegistry(store: store)
        await registry.retain(["a.x"])
        let fake = FakeSource()

        await registry.register(fake)

        #expect(fake.startCount == 1)
    }

    @Test("shutdown zatrzymuje wszystkie źródła")
    func shutdown() async {
        let one = FakeSource(id: "one", provides: ["one.k"], snapshot: ["one.k": 1])
        let two = FakeSource(id: "two", provides: ["two.k"], snapshot: ["two.k": 1])
        let (registry, _) = await makeRegistry(one, two)
        await registry.retain(["one.k", "two.k"])

        await registry.shutdown()

        #expect(one.stopCount == 1)
        #expect(two.stopCount == 1)
    }

    @Test("retarget: źródło żądane przed i po zmianie nie restartuje się, a nieużywane staje")
    func retargetKeepsSharedSource() async {
        let shared = FakeSource(id: "shared", provides: ["s.*"], snapshot: [:])
        let old = FakeSource(id: "old", provides: ["o.*"], snapshot: [:])
        let new = FakeSource(id: "new", provides: ["n.*"], snapshot: [:])
        let (registry, _) = await makeRegistry(shared, old, new)
        let lease = await registry.retain(["s.a", "o.a"])

        await registry.retarget(lease, to: ["s.a", "n.a"])

        #expect(shared.startCount == 1)
        #expect(shared.stopCount == 0)
        #expect(old.stopCount == 1)
        #expect(new.startCount == 1)

        await registry.release(lease)
        #expect(shared.stopCount == 1)
        #expect(new.stopCount == 1)
    }

    @Test("retarget ponawia nieudany start tylko raz")
    func retargetRetriesOnce() async {
        let denied = FakeSource(provides: ["a.*"], snapshot: [:])
        denied.startError = .denied(.calendars)
        let (registry, _) = await makeRegistry(denied)
        let lease = await registry.retain(["a.x"])
        let attempts = denied.startAttempts

        await registry.retarget(lease, to: ["a.y"])

        #expect(denied.startAttempts == attempts + 1)
    }

    @Test("retarget na te same klucze nic nie robi: odmówione źródło nie dostaje kolejnej próby startu")
    func retargetToSameKeysDoesNotRetry() async {
        let fake = FakeSource()
        fake.startError = .denied(.accessibility)
        let (registry, _) = await makeRegistry(fake)
        let lease = await registry.retain(["a.x"])
        #expect(fake.startAttempts == 1)

        await registry.retarget(lease, to: ["a.x"])

        #expect(fake.startAttempts == 1)
    }

    @Test("retryFailed ponawia tylko nieudane źródła i nie rusza działających")
    func retryFailedRestartsOnlyFailed() async {
        let working = FakeSource(id: "ok", provides: ["ok.*"], snapshot: [:])
        let failing = FakeSource()
        failing.startError = .denied(.accessibility)
        let (registry, store) = await makeRegistry(working, failing)
        await registry.retain(["ok.x", "a.x"])
        #expect(await store.get(.sourceStatus("fake")) == "denied:accessibility")

        await registry.retryFailed()                    // zgoda wciąż nieprzyznana
        #expect(failing.startAttempts == 2)
        #expect(await store.get(.sourceStatus("fake")) == "denied:accessibility")

        failing.startError = nil                        // użytkownik przyznał zgodę
        await registry.retryFailed()
        #expect(await store.get(.sourceStatus("fake")) == "active")
        #expect(await store.get("a.x") == 1)
        #expect(working.startCount == 1)
        #expect(working.stopCount == 0)
    }

    @Test("retryFailed nie startuje źródeł, których nikt nie żąda")
    func retryFailedRespectsDemand() async {
        let fake = FakeSource()
        let (registry, _) = await makeRegistry(fake)
        await registry.retryFailed()
        #expect(fake.startAttempts == 0)
    }

    @Test("źródło może samo poprosić o ponowienie, np. po odpowiedzi na monit w tle")
    func sourceRequestsRetry() async {
        let fake = FakeSource()
        fake.startError = .unavailable("oczekiwanie na zgodę")
        let (registry, store) = await makeRegistry(fake)
        await registry.retain(["a.x"])
        let changes = await store.changes()
        var iterator = changes.makeAsyncIterator()

        fake.startError = nil
        fake.requestRetry()

        while let change = await iterator.next(), change.key != .sourceStatus("fake") {}
        #expect(await store.get(.sourceStatus("fake")) == "active")
    }

    @Test("retarget zwolnionej dzierżawy jej nie wskrzesza")
    func retargetOfReleasedLeaseIsIgnored() async {
        let fake = FakeSource(provides: ["a.*"], snapshot: [:])
        let (registry, _) = await makeRegistry(fake)
        let lease = await registry.retain(["other.key"])
        await registry.release(lease)

        await registry.retarget(lease, to: ["a.x"])

        #expect(fake.startCount == 0)
    }
}
