import Foundation
import HealthKit

enum HealthError: LocalizedError {
    case unavailable
    case denied
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .unavailable: return "Health data is not available."
        case .denied: return "Health access was not granted."
        case .writeFailed: return "The night could not be saved to Health."
        }
    }
}

struct HealthNight: Sendable {
    var bedtime: Date
    var wake: Date
    var asleep: TimeInterval
    var stages: [Stage]
}

final class HealthClient {
    private let store = HKHealthStore()

    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    private var sleepType: HKCategoryType? {
        HKObjectType.categoryType(forIdentifier: .sleepAnalysis)
    }

    func request() async throws {
        guard available, let sleepType else { throw HealthError.unavailable }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            store.requestAuthorization(toShare: [sleepType], read: [sleepType]) { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: HealthError.denied)
                }
            }
        }
    }

    func nights(since start: Date) async throws -> [HealthNight] {
        guard available, let sleepType else { throw HealthError.unavailable }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil, options: [])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: sleepType, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\HKCategorySample.startDate, order: .forward)]
        )
        let samples = try await descriptor.result(for: store)
        return Self.group(samples)
    }

    func write(_ night: SleepNight) async throws {
        guard available, let sleepType else { throw HealthError.unavailable }
        let inBed = HKCategorySample(
            type: sleepType,
            value: HKCategoryValueSleepAnalysis.inBed.rawValue,
            start: night.bedtime,
            end: night.wake
        )
        let asleepEnd = night.bedtime.addingTimeInterval(min(night.asleep, night.window))
        let asleep = HKCategorySample(
            type: sleepType,
            value: HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
            start: night.bedtime,
            end: max(asleepEnd, night.bedtime.addingTimeInterval(60))
        )
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            store.save([inBed, asleep]) { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: HealthError.writeFailed)
                }
            }
        }
    }

    private static func group(_ samples: [HKCategorySample]) -> [HealthNight] {
        var clusters: [[HKCategorySample]] = []
        var current: [HKCategorySample] = []
        var lastEnd: Date?

        for sample in samples {
            if let end = lastEnd, sample.startDate.timeIntervalSince(end) > 5 * 3600 {
                if !current.isEmpty { clusters.append(current) }
                current = []
            }
            current.append(sample)
            lastEnd = max(lastEnd ?? sample.endDate, sample.endDate)
        }
        if !current.isEmpty { clusters.append(current) }

        var result: [HealthNight] = []
        for cluster in clusters {
            guard
                let start = cluster.map(\.startDate).min(),
                let end = cluster.map(\.endDate).max()
            else { continue }

            let asleep = cluster
                .filter { Self.stage(for: $0.value) != nil && $0.value != HKCategoryValueSleepAnalysis.awake.rawValue }
                .reduce(0.0) { $0 + $1.endDate.timeIntervalSince($1.startDate) }
            guard asleep >= 45 * 60 else { continue }

            let stages = cluster.compactMap { sample -> Stage? in
                guard let kind = Self.stage(for: sample.value) else { return nil }
                return Stage(kind: kind, start: sample.startDate, end: sample.endDate)
            }

            result.append(
                HealthNight(
                    bedtime: start,
                    wake: end,
                    asleep: min(asleep, end.timeIntervalSince(start)),
                    stages: stages
                )
            )
        }
        return result
    }

    private static func stage(for value: Int) -> StageKind? {
        guard let analysis = HKCategoryValueSleepAnalysis(rawValue: value) else { return .unspecified }
        switch analysis {
        case .inBed: return nil
        case .awake: return .awake
        case .asleepCore: return .core
        case .asleepDeep: return .deep
        case .asleepREM: return .rem
        case .asleepUnspecified: return .unspecified
        default: return .unspecified
        }
    }
}
