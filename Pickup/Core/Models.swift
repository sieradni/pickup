import Foundation

enum SleepSource: String, Codable, Sendable {
    case pickup
    case health
    case manual

    var symbol: String {
        switch self {
        case .pickup: return "moon.fill"
        case .health: return "heart.fill"
        case .manual: return "hand.draw.fill"
        }
    }
}

enum StageKind: String, Codable, Sendable {
    case awake
    case rem
    case core
    case deep
    case unspecified
}

struct Stage: Codable, Hashable, Sendable {
    var kind: StageKind
    var start: Date
    var end: Date

    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

struct SleepNight: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var bedtime: Date
    var wake: Date
    var asleep: TimeInterval
    var source: SleepSource
    var stages: [Stage]

    init(
        id: UUID = UUID(),
        bedtime: Date,
        wake: Date,
        asleep: TimeInterval? = nil,
        source: SleepSource,
        stages: [Stage] = []
    ) {
        self.id = id
        self.bedtime = bedtime
        self.wake = wake
        self.asleep = asleep ?? max(0, wake.timeIntervalSince(bedtime))
        self.source = source
        self.stages = stages
    }

    /// Calendar day the night is filed under: the day you woke up.
    var day: Date { Calendar.current.startOfDay(for: wake) }

    var window: TimeInterval { max(0, wake.timeIntervalSince(bedtime)) }

    var awake: TimeInterval { max(0, window - asleep) }

    var midpoint: Date { bedtime.addingTimeInterval(window / 2) }

    var efficiency: Double { window > 0 ? min(1, asleep / window) : 0 }

    var hours: Double { asleep / 3600 }
}

struct Preferences: Codable, Equatable, Sendable {
    var goalHours: Double = 8
    var healthRead: Bool = true
    var healthWrite: Bool = true
    var haptics: Bool = true
}

struct Tracking: Codable, Equatable, Sendable {
    var bedtime: Date?
    var lastActive: Date?
    var wakeProbe: Date?
}
