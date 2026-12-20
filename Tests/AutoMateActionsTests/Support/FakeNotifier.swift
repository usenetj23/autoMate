import Foundation
@testable import AutoMateActions

final class FakeNotifier: NotificationPosting, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    private var failure: (any Error)?

    var posts: [String] { lock.withLock { recorded } }
    func fail(with error: (any Error)?) { lock.withLock { failure = error } }

    func post(title: String, body: String?) async throws {
        try lock.withLock {
            recorded.append("\(title)|\(body ?? "")")
            if let failure { throw failure }
        }
    }
}
