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

    /// The short word a row carries instead of an unexplained icon, so who
    /// recorded a session is readable at a glance.
    var tag: String {
        switch self {
        case .pickup: return "auto"
        case .health: return "health"
        case .manual: return "you"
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

/// One stretch of sleep: a night, or a nap. Several may share a wake day, so a
/// day is a group of sessions rather than a single record.
struct SleepSession: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var bedtime: Date
    var wake: Date
    var asleep: TimeInterval
    var source: SleepSource
    /// Night or nap. Decoded from the window for records stored before the
    /// two were told apart, which were all nights.
    var kind: SessionKind
    var stages: [Stage]
    var note: String
    /// Whether someone has looked at this session since the app recorded it on
    /// its own. A detected session starts false, so Now can offer to adjust it
    /// once instead of guessing silently forever.
    var reviewed: Bool

    init(
        id: UUID = UUID(),
        bedtime: Date,
        wake: Date,
        asleep: TimeInterval? = nil,
        source: SleepSource,
        kind: SessionKind? = nil,
        stages: [Stage] = [],
        note: String = "",
        reviewed: Bool = false
    ) {
        let window = max(0, wake.timeIntervalSince(bedtime))
        self.id = id
        self.bedtime = bedtime
        self.wake = wake
        self.asleep = asleep ?? window
        self.source = source
        self.kind = kind ?? SessionKind(window: window)
        self.stages = stages
        self.note = note
        self.reviewed = reviewed
    }

    /// Calendar day the session is filed under: the day you woke up.
    var day: Date { Calendar.current.startOfDay(for: wake) }

    var window: TimeInterval { max(0, wake.timeIntervalSince(bedtime)) }

    var awake: TimeInterval { max(0, window - asleep) }

    var midpoint: Date { bedtime.addingTimeInterval(window / 2) }

    var efficiency: Double { window > 0 ? min(1, asleep / window) : 0 }

    var hours: Double { asleep / 3600 }

    var isNap: Bool { kind == .nap }
}

/// Decoding tolerates missing or unknown fields so a future release can add
/// data without invalidating the sessions already on disk.
extension SleepSession {
    private enum Key: String, CodingKey {
        case id, bedtime, wake, asleep, source, kind, stages, note, reviewed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        let bed = try container.decode(Date.self, forKey: .bedtime)
        let wak = try container.decode(Date.self, forKey: .wake)

        let measured = try? container.decodeIfPresent(TimeInterval.self, forKey: .asleep)
        let origin = try? container.decodeIfPresent(SleepSource.self, forKey: .source)
        let kind = try? container.decodeIfPresent(SessionKind.self, forKey: .kind)
        let stages = (try? container.decodeIfPresent([Stage].self, forKey: .stages)) ?? []
        let note = (try? container.decodeIfPresent(String.self, forKey: .note)) ?? ""
        let reviewed = (try? container.decodeIfPresent(Bool.self, forKey: .reviewed)) ?? false

        self.init(
            id: (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID(),
            bedtime: bed,
            wake: wak,
            asleep: measured ?? max(0, wak.timeIntervalSince(bed)),
            source: origin ?? .pickup,
            kind: kind ?? SessionKind(window: max(0, wak.timeIntervalSince(bed))),
            stages: stages,
            note: note,
            reviewed: reviewed
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(id, forKey: .id)
        try container.encode(bedtime, forKey: .bedtime)
        try container.encode(wake, forKey: .wake)
        try container.encode(asleep, forKey: .asleep)
        try container.encode(source, forKey: .source)
        try container.encode(kind, forKey: .kind)
        try container.encode(stages, forKey: .stages)
        try container.encode(note, forKey: .note)
        try container.encode(reviewed, forKey: .reviewed)
    }
}

struct Preferences: Codable, Equatable, Sendable {
    var goalHours: Double = 8
    var healthRead: Bool = true
    var healthWrite: Bool = true
    var haptics: Bool = true
    var motionRead: Bool = true

    /// Whether a daytime rest motion finds is offered as a nap, once a day.
    var napDetection: Bool = true
}

/// Every preference decodes on its own, so adding one never resets the rest.
extension Preferences {
    private enum Key: String, CodingKey {
        case goalHours, healthRead, healthWrite, haptics, motionRead, napDetection
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        goalHours = (try? container.decodeIfPresent(Double.self, forKey: .goalHours)) ?? 8
        healthRead = (try? container.decodeIfPresent(Bool.self, forKey: .healthRead)) ?? true
        healthWrite = (try? container.decodeIfPresent(Bool.self, forKey: .healthWrite)) ?? true
        haptics = (try? container.decodeIfPresent(Bool.self, forKey: .haptics)) ?? true
        motionRead = (try? container.decodeIfPresent(Bool.self, forKey: .motionRead)) ?? true
        napDetection = (try? container.decodeIfPresent(Bool.self, forKey: .napDetection)) ?? true
    }
}

/// A daytime rest the app offers as a nap. Stillness is weak evidence — a desk,
/// a sofa and a nap look the same — so this is a question, not a record. It is
/// not counted, saved or written to Health until it is accepted, and a day is
/// only asked about once.
struct NapOffer: Codable, Equatable, Sendable {
    var bedtime: Date
    var wake: Date
    /// True once the offer was accepted or refused. The day keeps this marker
    /// so the next import cannot ask about a second still stretch of it.
    var settled: Bool

    var day: Date { Calendar.current.startOfDay(for: wake) }

    var window: TimeInterval { max(0, wake.timeIntervalSince(bedtime)) }

    var session: SleepSession {
        SleepSession(bedtime: bedtime, wake: wake, source: .pickup, kind: .nap)
    }
}

struct Tracking: Codable, Equatable, Sendable {
    var bedtime: Date?
    var lastActive: Date?
    var wakeProbe: Date?
    /// Times the phone was in use while a sleep was running, so a waking inside
    /// a night is recorded instead of being lost.
    var awake: [AwakeMark] = []
    /// The daytime rest motion would call a nap, while it waits for an answer.
    var napOffer: NapOffer?

    init(
        bedtime: Date? = nil,
        lastActive: Date? = nil,
        wakeProbe: Date? = nil,
        awake: [AwakeMark] = [],
        napOffer: NapOffer? = nil
    ) {
        self.bedtime = bedtime
        self.lastActive = lastActive
        self.wakeProbe = wakeProbe
        self.awake = awake
        self.napOffer = napOffer
    }
}

/// Every field decodes on its own, so a file written before a field existed
/// still restores the sleep that was running when the app closed.
extension Tracking {
    private enum Key: String, CodingKey {
        case bedtime, lastActive, wakeProbe, awake, napOffer
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        bedtime = try? container.decodeIfPresent(Date.self, forKey: .bedtime)
        lastActive = try? container.decodeIfPresent(Date.self, forKey: .lastActive)
        wakeProbe = try? container.decodeIfPresent(Date.self, forKey: .wakeProbe)
        awake = (try? container.decodeIfPresent([AwakeMark].self, forKey: .awake)) ?? []
        napOffer = (try? container.decodeIfPresent(NapOffer.self, forKey: .napOffer)) ?? nil
    }
}

/// A window the user deleted. Both imports look back in time — motion for a
/// week, Health for four months — so a deletion has to be remembered at least
/// as long, or a night that was thrown away returns at the next launch.
struct DeletedWindow: Codable, Equatable, Sendable {
    /// Past both horizons: the longest lookback the app does is 120 days.
    static let lifetime: TimeInterval = 150 * 24 * 3600

    var bedtime: Date
    var wake: Date
    var expires: Date

    var window: TimeInterval { max(0, wake.timeIntervalSince(bedtime)) }

    var session: SleepSession {
        SleepSession(bedtime: bedtime, wake: wake, source: .manual)
    }

    init(bedtime: Date, wake: Date, expires: Date = Date().addingTimeInterval(DeletedWindow.lifetime)) {
        self.bedtime = bedtime
        self.wake = wake
        self.expires = expires
    }
}
