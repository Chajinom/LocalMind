import Foundation

public struct MissionTask: Sendable, Equatable, Codable {
    public let id: String
    public let durationHours: Double
    public let reward: Double
    public let risk: Double
    public let requiredCrew: Int

    public init(id: String, durationHours: Double, reward: Double, risk: Double, requiredCrew: Int) {
        self.id = id
        self.durationHours = durationHours
        self.reward = reward
        self.risk = risk
        self.requiredCrew = requiredCrew
    }
}

public struct MissionPlan: Sendable, Equatable {
    public let selectedTaskIDs: [String]
    public let totalScore: Double
    public let totalDurationHours: Double

    public init(selectedTaskIDs: [String], totalScore: Double, totalDurationHours: Double) {
        self.selectedTaskIDs = selectedTaskIDs
        self.totalScore = totalScore
        self.totalDurationHours = totalDurationHours
    }
}

/// Plans missions by scoring tasks with a configurable arithmetic expression.
///
/// TODO(RETO): implement filtering, deterministic sorting and expression-result caching.
public actor MissionPlanner {
    private let evaluator: ExpressionEvaluator
    private let cache: QueryCache<String, Double>
    private var evaluations = 0

    public init(evaluator: ExpressionEvaluator = ExpressionEvaluator(), cacheTTL: TimeInterval = 120) {
        self.evaluator = evaluator
        self.cache = QueryCache(ttl: cacheTTL)
    }

    public func evaluationCount() -> Int {
        evaluations
    }

    public func plan(tasks: [MissionTask], crew: Int, scoreExpression: String) async throws -> MissionPlan {
        // BUG RETO #6: naive placeholder keeps impossible tasks, ignores the score expression,
        // input order and the cache entirely.
        var selected: [(task: MissionTask, score: Double)] = []
        for task in tasks {
            evaluations += 1
            let score = task.reward - task.risk
            selected.append((task, score))
        }
        return MissionPlan(
            selectedTaskIDs: selected.map(\.task.id),
            totalScore: selected.reduce(0) { $0 + $1.score },
            totalDurationHours: selected.reduce(0) { $0 + $1.task.durationHours }
        )
    }
}
