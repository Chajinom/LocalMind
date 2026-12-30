import XCTest
@testable import AtlasCore

final class HiddenAuditTests: XCTestCase {
    func testCacheDoesNotPoisonKeyWhenLoaderThrows() async {
        let cache = QueryCache<String, Int>(ttl: 60)
        let counter = LoaderCounter()
        struct ProbeError: Error {}
        do {
            _ = try await cache.value(for: "k") { () throws -> Int in
                _ = counter.increment()
                throw ProbeError()
            }
            XCTFail("expected first loader to throw")
        } catch {}
        do {
            let value = try await cache.value(for: "k") { () throws -> Int in
                _ = counter.increment()
                return 7
            }
            XCTAssertEqual(value, 7)
            XCTAssertEqual(counter.value, 2)
        } catch {
            XCTFail("second loader should retry, got \(error)")
        }
    }

    func testMissionPlannerRecomputesAfterTTLExpiry() async throws {
        let planner = MissionPlanner(cacheTTL: 0.05)
        let tasks = [MissionTask(id: "alpha", durationHours: 3, reward: 12, risk: 2, requiredCrew: 2)]
        _ = try await planner.plan(tasks: tasks, crew: 4, scoreExpression: "reward - risk * 2")
        let firstCount = await planner.evaluationCount()
        try await Task.sleep(nanoseconds: 80_000_000)
        _ = try await planner.plan(tasks: tasks, crew: 4, scoreExpression: "reward - risk * 2")
        let secondCount = await planner.evaluationCount()
        XCTAssertGreaterThan(secondCount, firstCount, "expired mission scores should be recomputed")
    }

    func testExpressionUnaryPlusAndNestedFunctions() throws {
        let evaluator = ExpressionEvaluator()
        XCTAssertEqual(try evaluator.evaluate("+2 + 3"), 5, accuracy: 0.0001)
        XCTAssertEqual(try evaluator.evaluate("max(2, min(10, 4))"), 4, accuracy: 0.0001)
    }
}
