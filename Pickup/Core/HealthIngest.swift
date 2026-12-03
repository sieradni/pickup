import Foundation

/// One Health sleep sample reduced to what grouping needs, so the pipeline can
/// be checked without HealthKit.
struct HealthSampleFact: Equatable, Sendable {
    var start: Date
    var end: Date
    /// nil means "in bed" only, which is not sleep.
    var kind: StageKind?
    var asleep: Bool
    /// Bundle identifier of whatever wrote the sample.
    var source: String?
}

struct HealthSession: Sendable {
    var bedtime: Date
    var wake: Date
    var asleep: TimeInterval
    var stages: [Stage]
}

/// Turns Health sleep samples into sessions. A day can hold several: a night
/// and the naps Health's other apps recorded during it.
enum HealthIngest {
    /// Anything further apart than this is a different session. Short enough
    /// that an afternoon nap stays out of the night before it.
    static let clusterGap: TimeInterval = 2.5 * 3600
    /// Below this there is not enough sleep to call it a session; the same
    /// floor the rest of the app uses for a nap.
    static let minimumAsleep: TimeInterval = SessionKind.napFloor

    /// Samples this app wrote itself are dropped first: a night the phone
    /// detected must never come back labelled as Health data, and the app's
    /// own samples must not shape the clusters either.
    static func sessions(from facts: [HealthSampleFact], ours: String) -> [HealthSession] {
        let usable = facts
            .filter { $0.source != ours }
            .sorted { $0.start < $1.start }
        guard !usable.isEmpty else { return [] }

        var clusters: [[HealthSampleFact]] = []
        var current: [HealthSampleFact] = []
        var lastEnd: Date?

        for fact in usable {
            if let end = lastEnd, fact.start.timeIntervalSince(end) > clusterGap {
                if !current.isEmpty { clusters.append(current) }
                current = []
            }
            current.append(fact)
            lastEnd = max(lastEnd ?? fact.end, fact.end)
        }
        if !current.isEmpty { clusters.append(current) }

        return clusters.compactMap { cluster -> HealthSession? in
            guard
                let start = cluster.map(\.start).min(),
                let end = cluster.map(\.end).max()
            else { return nil }

            let asleep = cluster
                .filter(\.asleep)
                .reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) }
            guard asleep >= minimumAsleep else { return nil }

            let stages = cluster.compactMap { fact in
                fact.kind.map { Stage(kind: $0, start: fact.start, end: fact.end) }
            }
            return HealthSession(
                bedtime: start,
                wake: end,
                asleep: min(asleep, end.timeIntervalSince(start)),
                stages: stages
            )
        }
    }
}
