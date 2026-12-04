import Foundation
import UIKit

enum HealthState: String, Sendable {
    case unknown
    case granted
    case denied
    case unavailable
}

/// What happened to a session that was typed in.
enum SaveOutcome: Equatable {
    case saved
    case conflict(day: Date)
    case invalid(DraftIssue)
}

/// Owns every session on the device and decides how sleep is measured:
/// a marked bedtime, the gap between two pickups, or Health when it knows
/// better. A day may hold a night and any number of naps; sessions are told
/// apart by their windows, never by the day alone.
@MainActor
final class Store: ObservableObject {
    static let shared = Store(folder: Store.defaultFolder)

    /// Where sessions, preferences and the live session are kept.
    static var defaultFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Pickup", isDirectory: true)
    }

    @Published private(set) var sessions: [SleepSession] = []
    @Published private(set) var prefs = Preferences()
    @Published private(set) var tracking = Tracking()
    @Published private(set) var health: HealthState = .unknown
    @Published private(set) var motion: MotionState = .unknown
    @Published private(set) var now = Date()

#if HEALTHKIT
    private let client = HealthClient()
#endif
    private let motions = MotionClient()
    private let folder: URL
    /// Where the background probe is booked. Injected so a check can run a
    /// store without the background scheduler.
    private let schedule: (Date) -> Void
    private var loaded = false
    private var importing = false
    private var importingMotion = false
    private var lastImport: Date?
    private var lastMotion: Date?

    /// A store over one folder. Opening the same folder again is a relaunch:
    /// the sessions, the preferences and the session still running all come
    /// back from disk.
    init(folder: URL, schedule: @escaping (Date) -> Void = { PickupTask.schedule(at: $0) }) {
        self.folder = folder
        self.schedule = schedule
    }

    // MARK: - Reading

    var sleeping: Bool { tracking.bedtime != nil }

    var elapsed: TimeInterval {
        guard let bedtime = tracking.bedtime else { return 0 }
        return max(0, now.timeIntervalSince(bedtime))
    }

    /// The most recent session, night or nap.
    var lastSession: SleepSession? { sessions.first }

    func session(_ id: UUID) -> SleepSession? { sessions.first { $0.id == id } }

    /// Every session filed under a wake day, oldest first.
    func sessionsOn(_ day: Date) -> [SleepSession] {
        let calendar = Calendar.current
        return sessions
            .filter { calendar.isDate($0.day, inSameDayAs: day) }
            .sorted { $0.bedtime < $1.bedtime }
    }

    /// A day with its total, naps included.
    func sleepDay(_ day: Date) -> SleepDay? {
        SleepDays.on(day, in: sessions)
    }

    /// The night a day is remembered by; a day with only naps has none.
    func night(for day: Date) -> SleepSession? {
        guard let longest = sleepDay(day)?.mainNight, longest.kind == .night else {
            return nil
        }
        return longest
    }

    /// The session the Now screen is about: today's latest, or the previous one.
    var today: SleepDay? { sleepDay(now) }

    /// The newest session the app recorded on its own, as long as nobody has
    /// looked at it yet and it is recent. Only that one asks: Health backfills
    /// a whole history in one go, and accepting the latest night must not hand
    /// the banner to an older import instead of clearing it.
    var pendingReview: SleepSession? {
        guard let latest = sessions.first(where: { $0.source != .manual }) else { return nil }
        guard
            !latest.reviewed,
            latest.wake > now.addingTimeInterval(-30 * 3600),
            latest.wake <= now.addingTimeInterval(60)
        else { return nil }
        return latest
    }

    /// The windows the app would propose for a day, best first. Nothing is
    /// written here: a guess is offered, never applied behind the back of
    /// whoever is entering a session.
    func suggestions(kind: SessionKind, day: Date) -> [SleepSuggestion] {
        load()
        switch kind {
        case .night:
            return SleepSuggestions.nightOptions(
                for: day,
                sessions: sessions,
                goalHours: prefs.goalHours,
                now: Date(),
                phoneDown: tracking.bedtime,
                lastActive: tracking.lastActive
            )
        case .nap:
            return SleepSuggestions.napOptions(for: day, sessions: sessions, now: Date())
        }
    }

    func suggestion(kind: SessionKind, day: Date) -> SleepSuggestion? {
        suggestions(kind: kind, day: day).first
    }

    /// Marks a detected session as looked at, so the Now screen stops offering
    /// to adjust it. Nothing about the session itself changes.
    func markReviewed(_ id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }), !sessions[index].reviewed else { return }
        sessions[index].reviewed = true
        saveSessions()
    }

    // MARK: - Lifecycle

    func load() {
        guard !loaded else { return }
        loaded = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The file keeps its original name so sessions recorded before naps
        // existed are still found.
        sessions = read([SleepSession].self, "nights.json") ?? []
        prefs = read(Preferences.self, "prefs.json") ?? Preferences()
        tracking = read(Tracking.self, "tracking.json") ?? Tracking()
        motion = motions.state
        sortSessions()
    }

    func refresh() async {
        load()
        now = Date()
#if HEALTHKIT
        if prefs.healthRead {
            await importHealth()
        }
#endif
        closeIfNeeded(at: now)
        if prefs.motionRead {
            await importMotion()
        }
        schedule(Probe.next(from: now, sessions: sessions))
    }

    func tick(_ date: Date) {
        now = date
    }

    func noteBackground() {
        load()
        tracking.lastActive = Date()
        saveTracking()
        schedule(Probe.next(from: Date(), sessions: sessions))
    }

    /// Called by the background probe: the phone is unlocked, so this is a pickup.
    /// Returns whether the wake time was kept, so the probe knows when to try again.
    @discardableResult
    func recordProbe(_ date: Date) -> Bool {
        load()
        guard UIApplication.shared.isProtectedDataAvailable else { return false }
        let hour = Calendar.current.component(.hour, from: date)
        guard hour >= 3, hour <= 15 else { return false }
        if let bedtime = tracking.bedtime, date.timeIntervalSince(bedtime) < 4 * 3600 { return false }
        tracking.wakeProbe = min(tracking.wakeProbe ?? date, date)
        saveTracking()
        return true
    }

    // MARK: - Tracking

    func toggleSleep() {
        load()
        if let bedtime = tracking.bedtime {
            let picked = min(tracking.wakeProbe ?? Date(), Date())
            let wake = max(picked, bedtime.addingTimeInterval(SessionKind.napFloor))
            tracking.bedtime = nil
            tracking.wakeProbe = nil
            saveTracking()
            // The window decides what it was: a nap stays a nap. The session is
            // written now, so a relaunch can never see it as still running.
            insert(SleepSession(bedtime: bedtime, wake: wake, source: .manual))
            Feedback.success(prefs.haptics)
        } else {
            tracking.bedtime = Date()
            tracking.wakeProbe = nil
            saveTracking()
            Feedback.tap(prefs.haptics)
        }
    }

    private func closeIfNeeded(at date: Date) {
        if let bedtime = tracking.bedtime {
            let wake = min(tracking.wakeProbe ?? date, date)
            guard isMorning(wake, after: bedtime) else { return }
            tracking.bedtime = nil
            tracking.wakeProbe = nil
            saveTracking()
            insert(SleepSession(bedtime: bedtime, wake: wake, source: .manual))
            return
        }

        guard let last = tracking.lastActive else { return }
        let wake = min(tracking.wakeProbe ?? date, date)
        guard let session = gapSession(from: last, to: wake) else {
            if tracking.wakeProbe != nil {
                tracking.wakeProbe = nil
                saveTracking()
            }
            return
        }
        tracking.lastActive = date
        tracking.wakeProbe = nil
        saveTracking()
        insert(session)
    }

    /// A night only ends on a pickup far enough from bedtime to be morning.
    /// Opening the app at 3am must not end the night.
    private func isMorning(_ wake: Date, after bedtime: Date) -> Bool {
        let elapsed = wake.timeIntervalSince(bedtime)
        guard elapsed >= 2.5 * 3600, elapsed <= 18 * 3600 else { return false }
        if elapsed >= 5 * 3600 { return true }
        let hour = Calendar.current.component(.hour, from: wake)
        return hour >= 5 && hour <= 13
    }

    /// A session without a marked bedtime: the phone was put down, then picked
    /// up. Long evening gaps are nights, short daytime ones are naps.
    private func gapSession(from start: Date, to end: Date) -> SleepSession? {
        if let night = SessionRules.night(start, end), !covered(night) {
            return night
        }
        // A short gap between two app opens is a switched-off screen, not a
        // nap. Motion is the reliable nap signal; this path needs a long rest.
        guard prefs.napDetection,
              let nap = SessionRules.nap(start, end),
              nap.window >= SessionRules.gapNapFloor,
              !covered(nap)
        else { return nil }
        return nap
    }

    /// True when any recorded session already covers part of this window.
    private func covered(_ session: SleepSession) -> Bool {
        !SessionRules.covering(session, in: sessions).isEmpty
    }

    // MARK: - Editing

    /// The one write path for a session that was typed in or corrected. A
    /// window already covered by another session is a conflict unless the
    /// caller has confirmed replacing it, so a new nap never silently swallows
    /// part of the night beside it.
    @discardableResult
    func save(_ draft: NightDraft, replacingOverlap: Bool = false) -> SaveOutcome {
        load()
        if let issue = draft.validate(in: sessions) {
            if issue != .overlapsExisting { return .invalid(issue) }
            guard replacingOverlap else { return .conflict(day: draft.day) }
        }

        let existing = draft.id.flatMap { session($0) }
        var entry = draft.night(existing: existing)
        // Saving is the user looking at the times, whether they changed them or
        // not, so an accepted detection stops asking to be adjusted.
        entry.reviewed = true

        // A corrected session becomes the app's own record, so neither
        // detection nor Health can overrule what was typed in.
        if let existing {
            let corrected = existing.bedtime != entry.bedtime
                || existing.wake != entry.wake
                || abs(existing.asleep - entry.asleep) >= 60
            if corrected { entry.source = .manual }
        }

        let overlapping = sessions.filter { $0.id != entry.id && SessionRules.overlaps($0, entry) }
        if !overlapping.isEmpty {
            guard replacingOverlap else { return .conflict(day: draft.day) }
            for other in overlapping { delete(other.id) }
        }

        if let index = sessions.firstIndex(where: { $0.id == entry.id }) {
            sessions[index] = entry
        } else {
            sessions.append(entry)
        }
        saveSessions()

        if existing != nil {
            syncEdited(entry)
        } else {
            writeToHealth(entry)
        }
        return .saved
    }

    @discardableResult
    func add(_ draft: NightDraft) -> SaveOutcome {
        save(draft)
    }

    @discardableResult
    func replace(day: Date, with draft: NightDraft) -> SaveOutcome {
        save(draft, replacingOverlap: true)
    }

    /// Wake days in the last `back` days with no night on them, newest first.
    /// A day that has only naps still counts as missing a night.
    func missingDays(back: Int = 30, calendar: Calendar = .current) -> [Date] {
        let today = calendar.startOfDay(for: Date())
        let covered = Set(
            sessions
                .filter { $0.kind == .night }
                .map { calendar.startOfDay(for: $0.day) }
        )
        return (0..<max(0, back)).compactMap { offset -> Date? in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return covered.contains(day) ? nil : day
        }
    }

    /// Removes a session and hands it back, so the caller can offer an undo.
    @discardableResult
    func delete(_ id: UUID) -> SleepSession? {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = sessions[index]
        sessions.remove(at: index)
        saveSessions()
        syncDeleted(id, source: removed.source)
        return removed
    }

    func restore(_ session: SleepSession) {
        load()
        guard self.session(session.id) == nil else { return }
        sessions.append(session)
        saveSessions()
        writeToHealth(session)
    }

    func setBedtime(_ id: UUID, to time: Date) {
        guard let found = session(id) else { return }
        var draft = NightDraft(night: found)
        draft.setBed(time)
        save(draft)
    }

    func setWake(_ id: UUID, to time: Date) {
        guard let found = session(id) else { return }
        var draft = NightDraft(night: found)
        draft.setWake(time)
        save(draft)
    }

    func setGoal(_ hours: Double) {
        prefs.goalHours = min(10, max(4, hours))
        write(prefs, "prefs.json")
    }

    func setHaptics(_ enabled: Bool) {
        prefs.haptics = enabled
        write(prefs, "prefs.json")
        Feedback.tap(enabled)
    }

    func setNapDetection(_ enabled: Bool) async {
        prefs.napDetection = enabled
        write(prefs, "prefs.json")
        guard enabled else { return }
        lastMotion = nil
        await importMotion()
    }

#if HEALTHKIT
    func setHealthRead(_ enabled: Bool) async {
        prefs.healthRead = enabled
        write(prefs, "prefs.json")
        guard enabled else { return }
        guard await ensureAccess() else { return }
        lastImport = nil
        await importHealth()
    }

    func setHealthWrite(_ enabled: Bool) async {
        prefs.healthWrite = enabled
        write(prefs, "prefs.json")
        if enabled { _ = await ensureAccess() }
    }
#endif

    func setMotionRead(_ enabled: Bool) async {
        prefs.motionRead = enabled
        write(prefs, "prefs.json")
        guard enabled else { return }
        guard await ensureMotion() else { return }
        lastMotion = nil
        await importMotion()
    }

    // MARK: - Inserting

    /// A detected or marked session. When it is another view of a session that
    /// already exists — motion and a probe often see the same rest — the two
    /// are merged; otherwise it sits beside the day's other sessions.
    private func insert(_ session: SleepSession) {
        let existing = SessionRules.matching(session, in: sessions)
        let merged = existing.map { SleepMerge.merge($0, session) } ?? session

        if let existing, let index = sessions.firstIndex(where: { $0.id == existing.id }) {
            sessions[index] = merged
        } else {
            sessions.append(merged)
        }
        saveSessions()

        writeToHealth(merged)
    }

    /// Health mirrors only the sessions this app recorded; another device's
    /// samples are never rewritten or deleted.
    private func writeToHealth(_ session: SleepSession) {
#if HEALTHKIT
        guard session.source != .health, prefs.healthWrite else { return }
        Task {
            guard await ensureAccess() else { return }
            try? await client.write(session)
        }
#endif
    }

#if HEALTHKIT
    private var healthWork: [UUID: Task<Void, Never>] = [:]

    /// Date pickers deliver a value per tick, so Health is updated once the
    /// edit settles rather than on every change.
    private func syncEdited(_ session: SleepSession) {
        guard session.source != .health, prefs.healthWrite else { return }
        healthWork[session.id]?.cancel()
        healthWork[session.id] = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            guard await ensureAccess() else { return }
            try? await client.remove(session.id)
            try? await client.write(session)
        }
    }

    private func syncDeleted(_ id: UUID, source: SleepSource?) {
        healthWork[id]?.cancel()
        healthWork[id] = nil
        guard source != .health, prefs.healthWrite else { return }
        Task {
            guard await ensureAccess() else { return }
            try? await client.remove(id)
        }
    }
#else
    private func syncEdited(_ session: SleepSession) {}
    private func syncDeleted(_ id: UUID, source: SleepSource?) {}
#endif

    // MARK: - Health

#if HEALTHKIT
    private func ensureAccess() async -> Bool {
        guard client.available else {
            health = .unavailable
            return false
        }
        if health == .granted { return true }
        if health == .denied { return false }
        do {
            try await client.request()
            health = .granted
            return true
        } catch {
            health = .denied
            return false
        }
    }

    private func importHealth() async {
        guard !importing else { return }
        if let lastImport, Date().timeIntervalSince(lastImport) < 600 { return }
        guard await ensureAccess() else { return }
        importing = true
        defer { importing = false }

        let start = Calendar.current.date(byAdding: .day, value: -120, to: Date()) ?? Date()
        guard let fetched = try? await client.sessions(since: start) else { return }

        for item in fetched {
            let session = SleepSession(
                bedtime: item.bedtime,
                wake: item.wake,
                asleep: item.asleep,
                source: .health,
                stages: item.stages
            )
            if let existing = SessionRules.matching(session, in: sessions),
               let index = sessions.firstIndex(where: { $0.id == existing.id }) {
                sessions[index] = SleepMerge.merge(existing, session)
            } else {
                sessions.append(session)
            }
        }
        lastImport = Date()
        saveSessions()
    }
#endif

    // MARK: - Motion

    private func ensureMotion() async -> Bool {
        guard motions.available else {
            motion = .unavailable
            return false
        }
        if motion == .granted { return true }
        if motion == .denied { return false }
        let granted = await motions.request()
        motion = granted ? .granted : .denied
        return granted
    }

    /// Backfills the last seven days of phone-at-rest windows, which is all the
    /// history iOS keeps. Silent: nothing detected here is written to Health.
    private func importMotion() async {
        guard !importingMotion else { return }
        if let lastMotion, Date().timeIntervalSince(lastMotion) < 600 { return }
        guard motion != .denied, motion != .unavailable else { return }
        if motion == .unknown {
            guard await ensureMotion() else { return }
        }

        importingMotion = true
        defer { importingMotion = false }
        lastMotion = Date()

        let since = Date().addingTimeInterval(-7 * 24 * 3600)
        guard let rests = try? await motions.rests(from: since) else { return }

        var changed = false
        for rest in rests {
            guard !overlapsLive(rest), let session = motionSession(rest) else { continue }
            if let existing = SessionRules.matching(session, in: sessions),
               let index = sessions.firstIndex(where: { $0.id == existing.id }) {
                let merged = SleepMerge.merge(sessions[index], session)
                guard merged != sessions[index] else { continue }
                sessions[index] = merged
            } else {
                sessions.append(session)
            }
            changed = true
        }
        if changed { saveSessions() }
    }

    private func overlapsLive(_ rest: MotionRest) -> Bool {
        guard let bedtime = tracking.bedtime else { return false }
        return rest.end > bedtime
    }

    /// A still phone is a night when it went down in the evening and came back
    /// in the morning, and a nap when the stillness is short and daytime.
    /// Anything else is a coffee break, not a session.
    private func motionSession(_ rest: MotionRest) -> SleepSession? {
        guard let session = SessionRules.session(from: rest) else { return nil }
        if session.kind == .nap, !prefs.napDetection { return nil }
        return session
    }

    // MARK: - Persistence

    private func sortSessions() {
        sessions.sort { $0.wake > $1.wake }
    }

    private func saveSessions() {
        sortSessions()
        write(sessions, "nights.json")
    }

    private func saveTracking() {
        write(tracking, "tracking.json")
    }

    private func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        let url = folder.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func write<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }
}
