import Foundation
import Testing
import AutoMateCore
@testable import AutoMateSources

@Suite("AppSource")
struct AppSourceTests {
    private let xcode = AppSnapshot(frontmostBundleID: "com.apple.dt.Xcode", frontmostName: "Xcode",
                                    running: ["com.apple.dt.Xcode", "com.apple.finder"])

    @Test("mapper: aplikacja na wierzchu i zbiór uruchomionych")
    func mapper() {
        let s = AppStateMapper.state(from: xcode)
        #expect(s["app.frontmost.bundle_id"] == "com.apple.dt.Xcode")
        #expect(s["app.frontmost.name"] == "Xcode")
        #expect(s["app.running"] == .set(["com.apple.dt.Xcode", "com.apple.finder"]))
    }

    @Test("running_all obejmuje aplikacje bez ikony w Docku, a running zostaje dla reguł")
    func runningAllIncludesBackgroundApps() {
        let snapshot = AppSnapshot(
            frontmostBundleID: nil, frontmostName: nil, running: ["com.a"], runningAll: ["com.a", "com.agent"])
        let s = AppStateMapper.state(from: snapshot)
        #expect(s["app.running"] == .set(["com.a"]))
        #expect(s["app.running_all"] == .set(["com.a", "com.agent"]))
        #expect(AppSource.knownKeys.contains("app.running_all"))
    }

    @Test("brak aplikacji na wierzchu nie publikuje kluczy frontmost, ale running zostaje")
    func noFrontmost() {
        let s = AppStateMapper.state(from: AppSnapshot(frontmostBundleID: nil, frontmostName: nil, running: []))
        #expect(s["app.frontmost.bundle_id"] == nil)
        #expect(s["app.running"] == .set([]))
        #expect(AppStateMapper.allKeys.contains("app.frontmost.name"))
    }

    @Test("zmiana aplikacji emituje update i usuwa nieobecne klucze")
    func changeEmitsAndRemoves() async throws {
        let provider = FakeAppProvider(xcode)
        let source = AppSource(provider: provider, debounce: .zero)
        let (stream, continuation) = AsyncStream<StateUpdate>.makeStream()
        var updates = stream.makeAsyncIterator()
        try await source.start(emit: { continuation.yield($0) })

        provider.setSnapshot(AppSnapshot(frontmostBundleID: nil, frontmostName: nil, running: ["com.apple.finder"]))
        provider.trigger()

        let update = await updates.next()
        #expect(update?.values["app.running"] == .set(["com.apple.finder"]))
        #expect(update?.removed == ["app.frontmost.bundle_id", "app.frontmost.name"])
    }

    @Test("snapshot() i stop()")
    func snapshotAndStop() async throws {
        let provider = FakeAppProvider(xcode)
        let source = AppSource(provider: provider)
        #expect(await source.snapshot()["app.frontmost.name"] == "Xcode")
        try await source.start(emit: { _ in })
        await source.stop()
        #expect(provider.stopCount == 1)
    }
}
