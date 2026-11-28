import XCTest
@testable import nexus_shell

final class BatchCommandServiceTests: XCTestCase {
    actor ConcurrencyProbe {
        var active = 0
        var peak = 0
        func enter() { active += 1; peak = max(peak, active) }
        func exit() { active -= 1 }
    }

    func testWorkerPoolNeverExceedsFiveAndPreservesOrder() async {
        let probe = ConcurrencyProbe()
        let values = Array(0..<17)
        let results = await BatchCommandService.mapConcurrently(values: values) { value in
            await probe.enter()
            try? await Task.sleep(for: .milliseconds(20))
            await probe.exit()
            return value * 2
        }
        let peak = await probe.peak
        XCTAssertLessThanOrEqual(peak, 5)
        XCTAssertEqual(results, values.map { $0 * 2 })
    }

    func testEmptyBatchReturnsEmptyResults() async {
        let results = await BatchCommandService.mapConcurrently(values: [Int]()) { $0 }
        XCTAssertTrue(results.isEmpty)
    }
}
