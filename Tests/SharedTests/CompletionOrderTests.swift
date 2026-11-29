import Foundation
@testable import Shared
import Testing

@Suite("Pass on results as they complete")
struct CompletionOrderTests {
    private actor Log {
        var values: [Int] = []
        func add(_ value: Int) { values.append(value) }
    }

    @Test("A fast result is passed on while a slow one is still running")
    func fastResultFirst() async {
        let log = Log()
        let release = AsyncStream<Void>.makeStream()
        let jobs: [@Sendable () async -> Int?] = [
            { for await _ in release.stream { break }; return 1 },
            { return 2 }
        ]
        await passOnAsCompleted(jobs, priority: .medium) { value in
            await log.add(value)
            if value == 2 { release.continuation.yield() }
        }
        #expect(await log.values == [2, 1])
    }

    @Test("A job without a result drops only itself")
    func failedJobDropped() async {
        let log = Log()
        let jobs: [@Sendable () async -> Int?] = [{ nil }, { 7 }]
        await passOnAsCompleted(jobs, priority: .medium) { await log.add($0) }
        #expect(await log.values == [7])
    }
}
