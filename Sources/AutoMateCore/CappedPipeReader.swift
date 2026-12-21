import Foundation

/// Reads a child process pipe as data arrives (a full pipe buffer would block the child), keeps at most `limit` bytes and discards
/// the rest, and stops waiting for end of file shortly after the child exits: a grandchild started in the background (`cmd &`)
/// inherits the write end and would otherwise keep a blocking `readToEnd` waiting until it ends.
///
/// Reading uses its own duplicate of the descriptor and a dispatch read source; the descriptor is closed only in the source's
/// cancel handler, so a read can never hit a closed (or reused) descriptor.
public final class CappedPipeReader: @unchecked Sendable {
    /// Default cap: enough for any status or result text, far from what a runaway script can print.
    public static let defaultLimit = 1_048_576
    /// How long to wait for end of file after the process exited.
    public static let endOfFileGrace: TimeInterval = 0.5
    private static let chunkSize = 65_536

    private let limit: Int
    private let lock = NSLock()
    private var buffer = Data()
    private var truncated = false
    private let ended = DispatchSemaphore(value: 0)
    private let queue = DispatchQueue(label: "pl.automate.pipe-reader")
    private let source: DispatchSourceRead?

    public init(_ handle: FileHandle, limit: Int = CappedPipeReader.defaultLimit) {
        self.limit = max(0, limit)
        let fd = dup(handle.fileDescriptor)
        try? handle.close()                                              // the duplicate is the only reader from now on
        guard fd >= 0 else {
            source = nil
            ended.signal()
            return
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        self.source = source
        source.setEventHandler { [weak self] in self?.drain(fd) }
        source.setCancelHandler { [weak self] in
            close(fd)
            self?.ended.signal()
        }
        source.resume()
    }

    deinit { source?.cancel() }

    /// Reads everything available; end of file cancels the source (which closes the descriptor).
    private func drain(_ fd: Int32) {
        var chunk = [UInt8](repeating: 0, count: Self.chunkSize)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, Self.chunkSize) }
            if count > 0 {
                append(Data(chunk[0..<count]))
                continue
            }
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN { return }
            source?.cancel()                                             // EOF or a read error
            return
        }
    }

    private func append(_ chunk: Data) {
        lock.withLock {
            let room = limit - buffer.count
            if chunk.count > room { truncated = true }
            if room > 0 { buffer.append(chunk.prefix(room)) }
        }
    }

    /// `true` when output beyond the cap was discarded.
    public var wasTruncated: Bool { lock.withLock { truncated } }

    /// Call after the process exited: waits up to `grace` for end of file, then stops reading and closes the pipe.
    /// Blocks the calling thread, so call it off the Swift concurrency pool.
    public func finish(grace: TimeInterval = CappedPipeReader.endOfFileGrace) -> Data {
        _ = ended.wait(timeout: .now() + grace)
        source?.cancel()
        queue.sync {}                                                    // a running read finishes before the result is taken
        return lock.withLock { buffer }
    }
}
