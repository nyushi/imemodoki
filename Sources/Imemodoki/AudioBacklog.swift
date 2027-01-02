import Foundation

/// A bounded async FIFO. Charging before allocation bounds our own queued PCM
/// payload (not framework buffers). Overflow seals the queue and is observable;
/// it must never silently produce a transcript with missing samples.
final class AudioBacklog<Value>: @unchecked Sendable {
    struct Packet: @unchecked Sendable {
        let value: Value
        let bytes: Int
    }

    struct Values: AsyncSequence, @unchecked Sendable {
        typealias Element = Value
        let backlog: AudioBacklog<Value>
        struct AsyncIterator: AsyncIteratorProtocol {
            var inner: AsyncStream<Packet>.Iterator
            let backlog: AudioBacklog<Value>
            mutating func next() async -> Value? {
                guard let packet = await inner.next() else { return nil }
                backlog.refund(packet.bytes)
                return packet.value
            }
        }
        func makeAsyncIterator() -> AsyncIterator {
            AsyncIterator(inner: backlog.stream.makeAsyncIterator(), backlog: backlog)
        }
    }

    private let lock = NSLock()
    private let maxBytes: Int
    private let maxPackets: Int
    private let stream: AsyncStream<Packet>
    private let sink: AsyncStream<Packet>.Continuation
    private var bytes = 0
    private var count = 0
    private var closed = false
    private var lost = false

    init(maxBytes: Int = 16 * 1024 * 1024, maxPackets: Int = 1024) {
        precondition(maxBytes > 0 && maxPackets > 0)
        self.maxBytes = maxBytes
        self.maxPackets = maxPackets
        (stream, sink) = AsyncStream.makeStream(of: Packet.self, bufferingPolicy: .bufferingOldest(maxPackets))
    }

    var values: Values { Values(backlog: self) }
    var failed: Bool { lock.withLock { lost } }

    @discardableResult
    func offer(bytes size: Int, make: () -> Value?) -> Bool {
        let accepted = lock.withLock {
            guard !closed else { return false }
            guard size > 0, size <= maxBytes - bytes, count < maxPackets else {
                lost = true
                closed = true
                return false
            }
            bytes += size
            count += 1
            return true
        }
        guard accepted else { sink.finish(); return false }
        guard let value = make() else {
            refund(size)
            fail()
            return false
        }
        switch sink.yield(Packet(value: value, bytes: size)) {
        case .enqueued:
            return true
        case .dropped(let packet):
            refund(packet.bytes)
            fail()
            return false
        case .terminated:
            refund(size)
            return false
        @unknown default:
            fail()
            return false
        }
    }

    func finish() {
        lock.withLock { closed = true }
        sink.finish()
    }

    private func fail() {
        lock.withLock { lost = true; closed = true }
        sink.finish()
    }

    private func refund(_ size: Int) {
        lock.withLock {
            bytes -= size
            count -= 1
        }
    }
}

/// Cancellation handlers are synchronous. Reuse and join a single asynchronous
/// abort task rather than creating an untracked cleanup task per failure.
final class JoinedCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private let abort: @Sendable () async -> Void
    init(_ abort: @escaping @Sendable () async -> Void) { self.abort = abort }
    func request() {
        lock.withLock {
            if task == nil { task = Task { [abort] in await abort() } }
        }
    }
    private func current() -> Task<Void, Never>? { lock.withLock { task } }
    func wait() async { await current()?.value }
}
