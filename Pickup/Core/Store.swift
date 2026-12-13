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

/// Something the phone could not do with the file the app keeps sessions in.
enum StorageIssue: Equatable, Sendable {
    /// A saved file was there but could not be read. A copy is kept beside it,
    /// so the next save is never the thing that loses what was there.
    case unreadable
    /// The last change could not be written to the phone.
    case unwritable

    var message: String {
        switch self {
        case .unreadable:
            return "Saved sleep could not be read. A copy was kept, and new sessions are saved beside it."
        case .unwritable:
            return "The last change could not be saved to this phone."
        }
    }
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
    /// A storage problem worth telling someone about, cleared when a write
    /// succeeds again.
    @Published private(set) var storageIssue: StorageIssue?
    /// What the last deletion or replacement was, while undo is still offered.
    @Published private(set) var undoLabel: String?

#if HEALTHKIT
    private let client = HealthClient()
#endif
    private let motions: any MotionSource
    private let folder: URL
    /// Where the background probe is booked. Injected so a check can run a
    /// store without the background scheduler.
    private let schedule: (Date) -> Void
    private var loaded = false
    private var importing = false
    private var importingMotion = false
    private var lastImport: Date?
    private var lastMotion: Date?
    /// Windows the user deleted, so no import offers them back at a later
    /// launch. Persisted beside the sessions.
    private var deletedWindows: [DeletedWindow] = []
    private var deletionsLoaded = false
    private var undoAction: (@MainActor () -> Void)?
    private var undoWork: Task<Void, Never>?

    /// A store over one folder. Opening the same folder again is a relaunch:
    /// the sessions, the preferences and the session still running all come
    /// back from disk.
    init(
        folder: URL,
        schedule: @escaping (Date) -> Void = { PickupTask.schedule(at: $0) },
        motion: any MotionSource = MotionClient()
    ) {
        self.folder = folder
        self.schedule = schedule
        self.motions = motion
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

    /// A daytime rest motion found and would call a nap. It is a question, not
    /// a record: nothing is counted, saved or sent to Health until it is
    /// accepted, and a day is only asked about once.
    var napOffer: SleepSession? {
        guard prefs.napDetection else { return nil }
        guard let offer = tracking.napOffer, !offer.settled else { return nil }
        guard offer.wake <= now.addingTimeInterval(60) else { return nil }
        guard offer.wake > now.addingTimeInterval(-30 * 3600) else { return nil }
        // Typing the nap in answers the question too.
        guard SessionRules.covering(offer.session, in: sessions).isEmpty else { return nil }
        return offer.session
    }

    /// Adds the offered rest as a nap. The day counts as answered either way,
    /// so a desk day is asked about once, not once per still stretch.
    @discardableResult
    func acceptNapOffer() -> SaveOutcome? {
        load()
        guard let offer = tracking.napOffer, !offer.settled else { return nil }
        settleNapOffer()
        return save(NightDraft(night: offer.session))
    }

    /// Says no to the offered rest. Its window is remembered, so neither motion
    /// nor Health offers it back, and the day is not asked about again.
    func dismissNapOffer() {
        load()
        guard let offer = tracking.napOffer, !offer.settled else { return }
        remember(offer.session)
        settleNapOffer()
    }

    private func settleNapOffer() {
        guard tracking.napOffer != nil else { return }
        tracking.napOffer?.settled = true
        saveTracking()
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
        loadDeletions()
    }

    /// The deleted windows on their own, so a reader can refresh them without
    /// touching sessions that an import has not saved yet.
    private func loadDeletions() {
        // A deletion outlives the history both imports look at, so a night the
        // user threw away is never offered back at a later launch.
        let now = Date()
        deletedWindows = (read([DeletedWindow].self, "deleted.json") ?? [])
            .filter { $0.expires > now }
        deletionsLoaded = true
    }

    func refresh() async {
        load()
        now = Date()
        syncSensorState()
        expireNapOffer()
#if HEALTHKIT
        if prefs.healthRead {
            await importHealth()
        }
#endif
        closeRunning(at: now)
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
        let date = Date()
        let night = tracking.lastActive.map {
            SessionRules.nightInProgress(from: $0, to: date)
        } ?? false
        // Going quiet in the small hours is part of the night already in
        // progress, so its onset stays where the phone first went down. Moving
        // it forward here would cut the night at the time of the waking.
        if !night { tracking.lastActive = date }
        saveTracking()
        schedule(Probe.next(from: date, sessions: sessions))
    }

    /// Called by the background probe: the phone is unlocked, so this is a pickup
    /// or a waking inside the night. Returns whether the wake time was kept, so
    /// the probe knows when to try again.
    @discardableResult
    func recordProbe(_ date: Date) -> Bool {
        load()
        guard UIApplication.shared.isProtectedDataAvailable else { return false }
        let hour = Calendar.current.component(.hour, from: date)
        guard hour >= 3, hour <= 15 else { return false }

        if let bedtime = tracking.bedtime, date.timeIntervalSince(bedtime) < 4 * 3600 {
            // Unlocked soon after bed: awake inside the sleep, not its end.
            if date.timeIntervalSince(bedtime) >= 30 * 60 { noteAwake(date) }
            return false
        }
        guard WakeWindow.isMorning(date, sessions: sessions) else {
            // Unlocked hours before the usual wake: a waking, not the pickup.
            noteAwake(date)
            return false
        }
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
            // The window decides what it was: a nap stays a nap. The session is
            // written now, so a relaunch can never see it as still running.
            finish(bedtime: bedtime, wake: wake, source: .manual)
            Feedback.success(prefs.haptics)
        } else {
            tracking.bedtime = Date()
            tracking.wakeProbe = nil
            // Marks belong to the sleep they were seen in.
            tracking.awake = []
            saveTracking()
            Feedback.tap(prefs.haptics)
        }
    }

    /// Closes the session the phone was left in, if this moment is a pickup.
    /// A session nobody stopped is a detection, not something typed in, and a
    /// press left running for days is ended where a night would have ended.
    func closeRunning(at date: Date) {
        if let bedtime = tracking.bedtime {
            let wake = min(tracking.wakeProbe ?? date, date)
            if isMorning(wake, after: bedtime) {
                finish(bedtime: bedtime, wake: wake, source: .pickup)
                return
            }
            switch SessionRecovery.resolve(
                bedtime: bedtime,
                now: date,
                sessions: sessions,
                goalHours: prefs.goalHours
            ) {
            case .closed(let recovered):
                finish(bedtime: bedtime, wake: recovered, source: .pickup)
            case .discarded:
                // A press left running for days was a mistake, not a sleep:
                // nothing is invented for it.
                tracking.bedtime = nil
                tracking.wakeProbe = nil
                tracking.awake = []
                saveTracking()
            case .none:
                // The sleep is still running, so the phone being on now is a
                // waking inside it rather than the pickup that ends it.
                if wake.timeIntervalSince(bedtime) >= 30 * 60 { noteAwake(wake) }
            }
            return
        }

        guard let last = tracking.lastActive else { return }
        let wake = min(tracking.wakeProbe ?? date, date)
        guard let session = gapSession(from: last, to: wake) else {
            if SessionRules.nightInProgress(from: last, to: wake) {
                // Opened in the small hours: the night is still in progress, so
                // it keeps the onset the phone went down at and the waking is
                // remembered inside it.
                noteAwake(wake)
                return
            }
            if tracking.wakeProbe != nil {
                tracking.wakeProbe = nil
                saveTracking()
            }
            return
        }
        tracking.lastActive = date
        tracking.wakeProbe = nil
        let marks = tracking.awake
        tracking.awake = []
        saveTracking()
        insert(PhoneUse.applying(marks, to: session))
    }

    /// Records that the phone was in use inside a sleep. Only a sleep that is
    /// running or clearly underway is worth a mark: the same unlock at noon
    /// says nothing about any night.
    private func noteAwake(_ date: Date) {
        load()
        let running = tracking.bedtime != nil
        let underway = tracking.lastActive.map {
            SessionRules.nightInProgress(from: $0, to: date)
        } ?? false
        guard running || underway else { return }
        guard date.timeIntervalSinceNow <= 60 else { return }
        // Marks are about the sleep that is open now, so older ones go.
        tracking.awake.removeAll { $0.at < date.addingTimeInterval(-16 * 3600) }
        guard !tracking.awake.contains(where: { abs($0.at.timeIntervalSince(date)) < 5 * 60 }) else {
            return
        }
        tracking.awake.append(AwakeMark(at: date))
        saveTracking()
    }

    /// Writes the session a running bedtime ended at and clears the live one.
    /// The wakings the phone saw inside it become awake time in the record.
    private func finish(bedtime: Date, wake: Date, source: SleepSource) {
        let marks = tracking.awake
        tracking.bedtime = nil
        tracking.wakeProbe = nil
        tracking.awake = []
        saveTracking()
        insert(PhoneUse.applying(marks, to: SleepSession(bedtime: bedtime, wake: wake, source: source)))
    }

    /// A night only ends on a pickup far enough from bedtime to be morning.
    /// Opening the app at 3am must not end the night, and a window past the
    /// longest night is left to `SessionRecovery` rather than closed here.
    private func isMorning(_ wake: Date, after bedtime: Date) -> Bool {
        let elapsed = wake.timeIntervalSince(bedtime)
        guard elapsed >= 2.5 * 3600, elapsed <= NightDraft.longest else { return false }
        if elapsed >= 5 * 3600 { return true }
        let hour = Calendar.current.component(.hour, from: wake)
        return hour >= 5 && hour <= 13
    }

    /// A session without a marked bedtime: the phone was put down, then picked
    /// up. Only a long evening gap is a night; a shorter daytime gap between
    /// two app opens is a switched-off screen, not a nap, so this path never
    /// records one. Motion history and the Nap button record naps.
    private func gapSession(from start: Date, to end: Date) -> SleepSession? {
        guard let night = SessionRules.gap(from: start, to: end) else { return nil }
        let covering = SessionRules.covering(night, in: sessions)
        guard !covering.isEmpty else { return night }
        // A shorter detection already holds part of this sleep: motion saw the
        // hours from 03:30 before the morning open. The night from the phone's
        // own use is the better record when it is longer, so it takes the place
        // of those pieces instead of being thrown away.
        guard covering.allSatisfy({ piece in
            // Only a detected piece that sits inside this night can be replaced
            // by it. One that reaches outside holds time this window does not,
            // and dropping it would lose that time.
            piece.source == .pickup
                && piece.window < night.window
                && piece.bedtime >= night.bedtime.addingTimeInterval(-30 * 60)
                && piece.wake <= night.wake.addingTimeInterval(30 * 60)
        }) else {
            return nil
        }
        var merged = night
        let awake = covering.flatMap { $0.stages }.filter { $0.kind == .awake }
        if !awake.isEmpty {
            let stages = PhoneUse.awake([], plus: awake, from: merged.bedtime, to: merged.wake)
            if !stages.isEmpty {
                merged.stages = stages
                merged.asleep = max(0, merged.window - stages.reduce(0) { $0 + $1.duration })
            }
        }
        for piece in covering { remove(piece.id) }
        return merged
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
            // A replacement corrects those windows rather than rejecting them,
            // so it must not remember them as deleted.
            for other in overlapping { remove(other.id) }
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

        if !overlapping.isEmpty {
            let before = existing
            let replaced = overlapping
            let current = entry.id
            offerUndo(
                replaced.count == 1 ? "Session replaced" : "\(replaced.count) sessions replaced"
            ) { [weak self] in
                guard let self else { return }
                self.remove(current)
                for session in replaced { self.restore(session) }
                if let before { self.restore(before) }
            }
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

    /// Removes a session, remembers its window as one not to import again, and
    /// offers the undo every screen shows.
    @discardableResult
    func delete(_ id: UUID) -> SleepSession? {
        guard let removed = remove(id) else { return nil }
        remember(removed)
        offerUndo(removed.kind == .nap ? "Nap deleted" : "Session deleted") { [weak self] in
            guard let self else { return }
            self.restore(removed)
        }
        return removed
    }

    /// The sessions the app recorded on its own, newest first. A session typed
    /// in by hand, or imported from Health, is never one of them.
    func detected(kind: SessionKind? = nil) -> [SleepSession] {
        load()
        return sessions.filter { session in
            session.source == .pickup && (kind == nil || session.kind == kind)
        }
    }

    /// Removes every auto-detected session of a kind in one action, after one
    /// question, so a week of eager naps costs one tap instead of one each.
    /// Their windows are remembered, so neither Motion nor Health offers them
    /// back, and one undo puts them all back.
    @discardableResult
    func deleteDetected(kind: SessionKind? = nil) -> Int {
        let targets = detected(kind: kind)
        guard !targets.isEmpty else { return 0 }
        for target in targets where remove(target.id) != nil {
            remember(target)
        }
        offerUndo(
            targets.count == 1
                ? "1 detected session removed"
                : "\(targets.count) detected sessions removed"
        ) { [weak self] in
            guard let self else { return }
            for target in targets { self.restore(target) }
        }
        return targets.count
    }

    /// Takes a session off disk without deciding anything about its window.
    @discardableResult
    private func remove(_ id: UUID) -> SleepSession? {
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
        // Putting it back says the window was right after all.
        forget(session)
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
        guard enabled else {
            // A switch that is off must take its question with it.
            if tracking.napOffer != nil {
                tracking.napOffer = nil
                saveTracking()
            }
            return
        }
        lastMotion = nil
        await importMotion()
    }

#if HEALTHKIT
    func setHealthRead(_ enabled: Bool) async {
        prefs.healthRead = enabled
        write(prefs, "prefs.json")
        guard enabled else { return }
        guard await ensureAccess() else {
            // A switch must not stay on for access the phone has refused.
            reflect(healthRead: false)
            return
        }
        lastImport = nil
        await importHealth()
    }

    func setHealthWrite(_ enabled: Bool) async {
        prefs.healthWrite = enabled
        write(prefs, "prefs.json")
        guard enabled else { return }
        guard await ensureAccess() else {
            reflect(healthWrite: false)
            return
        }
    }
#endif

    func setMotionRead(_ enabled: Bool) async {
        prefs.motionRead = enabled
        write(prefs, "prefs.json")
        guard enabled else { return }
        guard await ensureMotion() else {
            // A switch must not stay on for a sensor the phone has refused.
            reflect(motionRead: false)
            return
        }
        lastMotion = nil
        await importMotion()
    }

    // MARK: - Inserting

    /// A detected or marked session. When it is another view of a session that
    /// already exists — motion and a probe often see the same rest — the two
    /// are merged; otherwise it sits beside the day's other sessions.
    private func insert(_ session: SleepSession) {
        let existing = SessionRules.matching(session, in: sessions)
        let merged = existing.map { SleepMerge.adopting($0, session) } ?? session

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
        guard await ensureAccess() else {
            // Keep the switch honest in this launch, not only the next one.
            syncSensorState()
            return
        }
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
            guard !isIgnored(session) else { continue }
            if let existing = SessionRules.matching(session, in: sessions),
               let index = sessions.firstIndex(where: { $0.id == existing.id }) {
                // The row keeps the identity its Health samples were written
                // under, or the next edit would orphan them.
                sessions[index] = SleepMerge.adopting(existing, session)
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
        // With motion reading off the phone records nothing itself, so no
        // import and no nap question can come from it.
        guard prefs.motionRead else { return }
        guard !importingMotion else { return }
        if let lastMotion, Date().timeIntervalSince(lastMotion) < 600 { return }
        guard motion != .denied, motion != .unavailable else { return }
        if motion == .unknown {
            guard await ensureMotion() else {
                // Keep the switch honest in this launch, not only the next one.
                syncSensorState()
                return
            }
        }

        importingMotion = true
        defer { importingMotion = false }
        lastMotion = Date()

        let since = Date().addingTimeInterval(-7 * 24 * 3600)
        guard let rests = try? await motions.rests(from: since, to: Date()) else { return }

        var changed = false
        var naps: [SleepSession] = []
        for rest in rests {
            guard !overlapsLive(rest), let session = motionSession(rest), !isIgnored(session) else {
                continue
            }
            // A still phone by day is a guess, not a record. It waits for an
            // answer instead of filling the log, so a day of short checks asks
            // one question at most.
            if session.kind == .nap {
                naps.append(session)
                continue
            }
            if let existing = SessionRules.matching(session, in: sessions),
               let index = sessions.firstIndex(where: { $0.id == existing.id }) {
                let merged = SleepMerge.adopting(sessions[index], session)
                guard merged != sessions[index] else { continue }
                sessions[index] = merged
            } else {
                sessions.append(session)
            }
            changed = true
        }
        if changed { saveSessions() }
        offerNap(from: naps, now: Date())
    }

    /// Offers the longest daytime rest of the last day or so as a nap, at most
    /// once per day. The offer is not a session: nothing reaches the log,
    /// totals, trends or Health until it is accepted.
    private func offerNap(from naps: [SleepSession], now: Date) {
        guard prefs.napDetection else { return }
        let recent = naps.filter {
            $0.wake <= now.addingTimeInterval(60)
                && $0.wake > now.addingTimeInterval(-30 * 3600)
                // A nap already on the log, typed in or imported from Health,
                // has answered the question for that window.
                && SessionRules.covering($0, in: sessions).isEmpty
        }
        // The newest day is the one worth asking about: a long nap yesterday
        // must not hide a short one today.
        guard let newestDay = recent.map(\.day).max() else { return }
        let sameDay = recent.filter { $0.day == newestDay }
        guard var best = sameDay.first else { return }
        for nap in sameDay.dropFirst() where nap.window > best.window
            || (nap.window == best.window && nap.wake < best.wake) {
            best = nap
        }

        // A day already asked about keeps its answer: accepting, refusing or
        // ignoring the question must not bring a second one for the same day.
        if let current = tracking.napOffer, current.day >= best.day { return }

        tracking.napOffer = NapOffer(bedtime: best.bedtime, wake: best.wake, settled: false)
        saveTracking()
    }

    /// An offer for a day that is long over is not worth a question any more.
    private func expireNapOffer() {
        guard let offer = tracking.napOffer else { return }
        // The offer is not kept once its day has passed, or once the question
        // is switched off, whichever comes first.
        guard !prefs.napDetection || offer.wake < now.addingTimeInterval(-30 * 3600) else { return }
        tracking.napOffer = nil
        saveTracking()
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

    // MARK: - Deletions, undo, and refused sensors

    /// Whether an automatically detected record of this window is one the user
    /// deleted. Both imports ask before writing, so a deletion survives a
    /// relaunch and the history each sensor keeps.
    func isIgnored(_ candidate: SleepSession) -> Bool {
        // Only the deletion list, never the sessions: this is asked inside an
        // import loop that has appended sessions it has not saved yet.
        if !deletionsLoaded { loadDeletions() }
        let now = Date()
        return deletedWindows.contains { $0.expires > now && covers($0, candidate) }
    }

    /// A window counts as the same sleep when most of the shorter one is shared,
    /// so a re-detected night is skipped while a nearby nap still gets through.
    private func covers(_ window: DeletedWindow, _ candidate: SleepSession) -> Bool {
        let shared = SessionRules.overlap(window.session, candidate)
        let shortest = min(window.window, candidate.window)
        guard shortest > 0 else { return false }
        return shared >= shortest * 0.5
    }

    private func remember(_ session: SleepSession) {
        if !deletionsLoaded { loadDeletions() }
        deletedWindows.removeAll { covers($0, session) }
        deletedWindows.append(
            DeletedWindow(bedtime: session.bedtime, wake: session.wake)
        )
        deletedWindows.removeAll { $0.expires <= Date() }
        write(deletedWindows, "deleted.json")
    }

    private func forget(_ session: SleepSession) {
        if !deletionsLoaded { loadDeletions() }
        let before = deletedWindows.count
        deletedWindows.removeAll { covers($0, session) }
        guard deletedWindows.count != before else { return }
        write(deletedWindows, "deleted.json")
    }

    /// The banner every screen shows: what was just removed and how to put it
    /// back. A replacement hands back everything it removed.
    private func offerUndo(_ label: String, _ action: @escaping @MainActor () -> Void) {
        undoWork?.cancel()
        undoLabel = label
        undoAction = action
        undoWork = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            clearUndo()
        }
    }

    func undoLastChange() {
        let action = undoAction
        clearUndo()
        action?()
    }

    func clearUndo() {
        undoWork?.cancel()
        undoWork = nil
        undoAction = nil
        undoLabel = nil
    }

    /// A stored preference must not claim tracking the phone will never do.
    private func syncSensorState() {
#if HEALTHKIT
        if prefs.healthRead, health == .denied || health == .unavailable {
            prefs.healthRead = false
            prefs.healthWrite = false
            write(prefs, "prefs.json")
        }
#endif
        if prefs.motionRead, motion == .denied || motion == .unavailable {
            prefs.motionRead = false
            write(prefs, "prefs.json")
        }
    }

    private func reflect(motionRead: Bool) {
        prefs.motionRead = motionRead
        write(prefs, "prefs.json")
    }

#if HEALTHKIT
    private func reflect(healthRead: Bool) {
        prefs.healthRead = healthRead
        write(prefs, "prefs.json")
    }

    private func reflect(healthWrite: Bool) {
        prefs.healthWrite = healthWrite
        write(prefs, "prefs.json")
    }
#endif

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
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            // Only the log is worth raising: preferences and tracking can be
            // rebuilt, but a session file that could not be read cannot.
            guard name == "nights.json" else { return nil }
            // Keep the unreadable file: it is the only copy of what was there,
            // and the next save must not be the thing that loses it.
            let backup = folder.appendingPathComponent("\(name).unreadable")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: url, to: backup)
            storageIssue = .unreadable
            return nil
        }
    }

    private func write<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else {
            storageIssue = .unwritable
            return
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Atomic: a failed write leaves the last good file in place.
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
            // Only a saved log clears the warning: a preference write must not
            // hide that the sessions themselves were never written.
            if name == "nights.json", storageIssue == .unwritable { storageIssue = nil }
        } catch {
            storageIssue = .unwritable
        }
    }
}
