import Foundation

private actor Counter {
    private(set) var count = 0
    func increment() { count += 1 }
}

@main struct ResourceLimitsTests {
    static func main() async throws {
        let q = AudioBacklog<Int>(maxBytes: 8, maxPackets: 2)
        precondition(q.offer(bytes: 4) { 1 })
        precondition(q.offer(bytes: 4) { 2 })
        var allocated = false
        precondition(!q.offer(bytes: 1) { allocated = true; return 3 })
        precondition(!allocated && q.failed)
        var received: [Int] = []
        for await item in q.values { received.append(item) }
        precondition(received == [1, 2])
        let drain = AudioBacklog<Int>(maxBytes: 4, maxPackets: 2)
        precondition(drain.offer(bytes: 4) { 7 })
        var iterator = drain.values.makeAsyncIterator()
        let first = await iterator.next()
        precondition(first == 7)
        precondition(drain.offer(bytes: 4) { 8 })
        drain.finish()
        precondition(!drain.offer(bytes: 1) { 9 })
        let second = await iterator.next()
        let end = await iterator.next()
        precondition(second == 8 && end == nil && !drain.failed)
        let cappedCount = AudioBacklog<Int>(maxBytes: 100, maxPackets: 1)
        precondition(cappedCount.offer(bytes: 1) { 1 })
        precondition(!cappedCount.offer(bytes: 1) { 2 } && cappedCount.failed)
        let failedAllocation = AudioBacklog<Int>(maxBytes: 10, maxPackets: 1)
        precondition(!failedAllocation.offer(bytes: 1) { nil } && failedAllocation.failed)
        let counter = Counter()
        let cancel = JoinedCancellation {
            try? await Task.sleep(for: .milliseconds(5))
            await counter.increment()
        }
        cancel.request(); cancel.request()
        await cancel.wait()
        let cancellationCount = await counter.count
        precondition(cancellationCount == 1)
        print("PASS audio FIFO byte/count bound; overflow before allocation, no silent drop, capacity reuse, joined one-shot cancellation")
    }
}
