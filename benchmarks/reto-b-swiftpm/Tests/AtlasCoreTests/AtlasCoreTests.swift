import XCTest
@testable import AtlasCore

final class LoaderCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        storage += 1
        return storage
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

final class AtlasCoreTests: XCTestCase {
    func testExpressionRespectsArithmeticPrecedence() throws {
        let evaluator = ExpressionEvaluator()
        XCTAssertEqual(try evaluator.evaluate("2 + 3 * 4"), 14, accuracy: 0.0001)
        XCTAssertEqual(try evaluator.evaluate("(2 + 3) * 4"), 20, accuracy: 0.0001)
    }

    func testExpressionSupportsUnaryMinusVariablesAndRealMinMax() throws {
        let evaluator = ExpressionEvaluator()
        XCTAssertEqual(try evaluator.evaluate("-(2 + 3) * 4"), -20, accuracy: 0.0001)
        XCTAssertEqual(try evaluator.evaluate("max(distance, 10) / 2", variables: ["distance": 18]), 9, accuracy: 0.0001)
        XCTAssertEqual(try evaluator.evaluate("min(distance, 10)", variables: ["distance": 18]), 10, accuracy: 0.0001)
    }

    func testQueryCacheExpiresEntriesAfterTTL() async throws {
        let cache = QueryCache<String, Int>(ttl: 0.05)
        let counter = LoaderCounter()
        let first = try await cache.value(for: "ephemeris") {
            counter.increment()
        }
        XCTAssertEqual(first, 1)
        try await Task.sleep(nanoseconds: 80_000_000)
        let second = try await cache.value(for: "ephemeris") {
            counter.increment()
        }
        XCTAssertEqual(second, 2)
        XCTAssertEqual(counter.value, 2)
    }

    func testQueryCacheCoalescesConcurrentLoadsForSameKey() async throws {
        let cache = QueryCache<String, Int>(ttl: 60)
        let counter = LoaderCounter()
        let results = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try await cache.value(for: "same-key") {
                        _ = counter.increment()
                        try await Task.sleep(nanoseconds: 30_000_000)
                        return 42
                    }
                }
            }
            var values: [Int] = []
            for try await value in group {
                values.append(value)
            }
            return values
        }
        XCTAssertEqual(results.count, 20)
        XCTAssertTrue(results.allSatisfy { $0 == 42 })
        XCTAssertEqual(counter.value, 1, "20 concurrent requests for the same key must share one in-flight loader")
    }

    func testMissionPlannerFiltersScoresSortsAndTotalsDeterministically() async throws {
        let planner = MissionPlanner()
        let tasks = [
            MissionTask(id: "beta", durationHours: 6, reward: 9, risk: 1, requiredCrew: 2),
            MissionTask(id: "delta", durationHours: 1, reward: 20, risk: 8, requiredCrew: 9),
            MissionTask(id: "alpha", durationHours: 3, reward: 12, risk: 2, requiredCrew: 2),
            MissionTask(id: "gamma", durationHours: 2, reward: 8, risk: 5, requiredCrew: 3)
        ]
        let plan = try await planner.plan(
            tasks: tasks,
            crew: 4,
            scoreExpression: "reward - risk * 2 + max(0, 5 - duration)"
        )
        XCTAssertEqual(plan.selectedTaskIDs, ["alpha", "beta", "gamma"])
        XCTAssertEqual(plan.totalScore, 18, accuracy: 0.0001)
        XCTAssertEqual(plan.totalDurationHours, 11, accuracy: 0.0001)
    }

    func testMissionPlannerCachesRepeatedMissionSignature() async throws {
        let planner = MissionPlanner()
        let tasks = [
            MissionTask(id: "alpha", durationHours: 3, reward: 12, risk: 2, requiredCrew: 2),
            MissionTask(id: "beta", durationHours: 6, reward: 9, risk: 1, requiredCrew: 2)
        ]
        let first = try await planner.plan(tasks: tasks, crew: 4, scoreExpression: "reward - risk * 2")
        let afterFirst = await planner.evaluationCount()
        XCTAssertGreaterThan(afterFirst, 0)
        let second = try await planner.plan(tasks: tasks, crew: 4, scoreExpression: "reward - risk * 2")
        let afterSecond = await planner.evaluationCount()
        XCTAssertEqual(first, second)
        XCTAssertEqual(afterSecond, afterFirst, "Repeating the exact same mission signature must reuse cached expression results")
    }
}
