#if HEALTHKIT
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

final class HealthClient {
    private let store = HKHealthStore()

    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    private var sleepType: HKCategoryType? {
        HKObjectType.categoryType(forIdentifier: .sleepAnalysis)
    }

    private var bundle: String { Bundle.main.bundleIdentifier ?? "" }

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

    /// Samples this app wrote are filtered out by `HealthIngest`, so a night it
    /// detected never returns labelled as Health data.
    func sessions(since start: Date) async throws -> [HealthSession] {
        guard available, let sleepType else { throw HealthError.unavailable }
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil, options: [])
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: sleepType, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\HKCategorySample.startDate, order: .forward)]
        )
        // Sorted oldest first so clusters form in time order.
        let samples = try await descriptor.result(for: store)
        return HealthIngest.sessions(from: samples.map(Self.fact), ours: bundle)
    }

    func write(_ night: SleepSession) async throws {
        guard available, let sleepType else { throw HealthError.unavailable }
        // The external UUID is how the app finds and replaces its own samples
        // later, without storing Health identifiers on disk.
        let metadata: [String: Any] = [HKMetadataKeyExternalUUID: night.id.uuidString]
        let inBed = HKCategorySample(
            type: sleepType,
            value: HKCategoryValueSleepAnalysis.inBed.rawValue,
            start: night.bedtime,
            end: night.wake,
            metadata: metadata
        )
        let asleepEnd = night.bedtime.addingTimeInterval(min(night.asleep, night.window))
        let asleep = HKCategorySample(
            type: sleepType,
            value: HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
            start: night.bedtime,
            end: max(asleepEnd, night.bedtime.addingTimeInterval(60)),
            metadata: metadata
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

    /// Removes only the samples this app wrote for a night, so a manual edit or
    /// delete in the app does not leave a stale night behind in Health.
    func remove(_ id: UUID) async throws {
        guard available, let sleepType else { throw HealthError.unavailable }
        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeyExternalUUID,
            operatorType: .equalTo,
            value: id.uuidString
        )
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: sleepType, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\HKCategorySample.startDate, order: .forward)]
        )
        let samples = try await descriptor.result(for: store)
        let mine = samples.filter { $0.sourceRevision.source.bundleIdentifier == bundle }
        guard !mine.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            store.delete(mine) { success, error in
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

    private static func fact(_ sample: HKCategorySample) -> HealthSampleFact {
        let kind = stage(for: sample.value)
        return HealthSampleFact(
            start: sample.startDate,
            end: sample.endDate,
            kind: kind,
            asleep: kind != nil && kind != .awake,
            source: sample.sourceRevision.source.bundleIdentifier
        )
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
#endif
