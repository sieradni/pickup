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

/// Whether the phone can find sleep by itself, and what is in the way if not.
enum DetectionState: Equatable, Sendable {
    case on
    /// Nobody has been asked for motion access yet.
    case notAsked
    /// Switched off in the app.
    case off
    /// Refused in the phone's settings, which only the person can change.
    case denied
    /// The device keeps no motion history.
    case unavailable
}

/// Owns every session on the device and decides how sleep is measured: motion
/// history first, then a marked bedtime or the gap between two pickups, and
/// Health when it knows better. A day may hold a night and any number of naps; sessions are told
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
    private let notifier: any SleepNotifier
    /// The time. Injected so a check can open the app at any hour of a day.
    private let clock: () -> Date
    private var loaded = false
    private var importing = false
    private var refreshing: Task<Void, Never>?
    private var lastImport: Date?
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
        motion: any MotionSource = MotionClient(),
        notifier: any SleepNotifier = SystemNotifier(),
        clock: @escaping () -> Date = { Date() }
    ) {
        self.folder = folder
        self.schedule = schedule
        self.motions = motion
        self.notifier = notifier
        self.clock = clock
        self.now = clock()
    }

    // MARK: - Reading

    var sleeping: Bool { tracking.bedtime != nil }

    /// Whether the running session is still too short to be a sleep, so ending
    /// it takes the press back instead of recording one.
    var justStarted: Bool { sleeping && elapsed < SessionKind.napFloor }

    var detection: DetectionState {
        switch motion {
        case .unavailable: return .unavailable
        case .denied: return .denied
        case .unknown: return prefs.motionRead ? .notAsked : .off
        case .granted: return prefs.motionRead ? .on : .off
        }
    }

    var elapsed: TimeInterval {
        guard let bedtime = tracking.bedtime else { return 0 }
        return max(0, now.timeIntervalSince(bedtime))
    }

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

    /// Nights recorded over the last week that nobody has looked at, other than
    /// the one already being asked about: what the app did on its own while it
    /// was not opened.
    var addedWhileAway: [SleepSession] {
        let current = pendingReview?.id
        return sessions.filter {
            $0.source == .pickup && !$0.reviewed && $0.id != current
                && $0.wake > now.addingTimeInterval(-8 * 24 * 3600)
        }
    }

    /// A daytime rest motion found that may have been sleep. It is a question, not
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
                now: clock(),
                phoneDown: tracking.bedtime,
                lastActive: tracking.lastActive
            )
        case .nap:
            return SleepSuggestions.napOptions(for: day, sessions: sessions, now: clock())
        }
    }

    func suggestion(kind: SessionKind, day: Date) -> SleepSuggestion? {
        suggestions(kind: kind, day: day).first
    }

    /// Accepts everything recorded while the app was closed, in one answer.
    func markAllReviewed() {
        load()
        guard sessions.contains(where: { $0.source == .pickup && !$0.reviewed }) else { return }
        for index in sessions.indices where sessions[index].source == .pickup {
            sessions[index].reviewed = true
        }
        saveSessions()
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
        let now = clock()
        deletedWindows = (read([DeletedWindow].self, "deleted.json") ?? [])
            .filter { $0.expires > now }
        deletionsLoaded = true
    }

    /// Brings the log up to date. Launching and coming to the front both ask
    /// for this at once, so a second call waits for the first instead of
    /// deciding what a night was before its motion history has been read.
    func refresh() async {
        if let refreshing {
            await refreshing.value
            return
        }
        let work = Task { await update() }
        refreshing = work
        await work.value
        refreshing = nil
    }

    private func update() async {
        load()
        now = clock()
        syncSensorState()
        expireNapOffer()
        notifier.clear()
#if HEALTHKIT
        if prefs.healthRead {
            await importHealth()
        }
#endif
        // The history comes first. This moment is when the app was opened,
        // which is only the wake when nothing better is known.
        let rests = await readMotion()
        closeRunning(at: now, rests: rests)
        if let rests { record(rests, at: now) }
        schedule(Probe.next(from: now, sessions: sessions))
    }

    /// Records the night while the app is closed. Returns whether it is done,
    /// so the caller knows whether to look again this morning.
    func probe(_ date: Date) async -> Bool {
        load()
        now = date
        let picked = recordProbe(date)
        guard let rests = await readMotion() else { return picked }

        // Nobody is here to say they are awake, so a rest has to have been over
        // for a while: a minute of movement at 06:10 is not a morning.
        let over = rests.filter { $0.closed && date.timeIntervalSince($0.end) >= Self.settled }
        if let bedtime = tracking.bedtime, let rest = WakeEvidence.rest(after: bedtime, in: over) {
            finish(bedtime: bedtime, rest: rest)
        }
        record(over, at: date)

        guard let night = sessions.first(where: {
            $0.kind == .night && $0.source != .manual && $0.wake > date.addingTimeInterval(-12 * 3600)
        }) else { return false }
        await announce(night)
        return true
    }

    /// How long a night has to have been over before it is recorded unseen.
    static let settled: TimeInterval = 20 * 60

    private func announce(_ night: SleepSession) async {
        guard prefs.morningSummary, !night.reviewed else { return }
        if let last = tracking.announced, night.wake.timeIntervalSince(last) < 4 * 3600 { return }
        guard await notifier.allowed() else { return }
        tracking.announced = night.wake
        saveTracking()
        await notifier.send(MorningSummary(night))
    }

    func tick(_ date: Date) {
        now = date
    }

    func noteBackground() {
        load()
        let date = clock()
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
        guard (3...15).contains(hour) || WakeWindow.isMorning(date, sessions: sessions) else { return false }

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
            let wake = min(tracking.wakeProbe ?? clock(), clock())
            guard wake.timeIntervalSince(bedtime) >= SessionKind.napFloor else {
                // Too short to be a sleep: the press was a mistake, and no
                // twenty minutes are invented to make a record out of it.
                discardRunning()
                Feedback.tap(prefs.haptics)
                return
            }
            // The window decides what it was: a nap stays a nap. The session is
            // written now, so a relaunch can never see it as still running.
            finish(bedtime: bedtime, wake: wake, source: .manual, basis: nil)
            Feedback.success(prefs.haptics)
        } else {
            tracking.bedtime = clock()
            now = clock()
            tracking.wakeProbe = nil
            // Marks belong to the sleep they were seen in.
            tracking.awake = []
            saveTracking()
            Feedback.tap(prefs.haptics)
        }
    }

    /// Closes the session the phone was left in. What motion saw decides when
    /// it ended; without that, this moment does if it could be the pickup, and
    /// the usual wake if the app was only opened long afterwards. A session
    /// nobody stopped is a detection, not something typed in.
    func closeRunning(at date: Date, rests: [MotionRest]? = nil) {
        if let bedtime = tracking.bedtime {
            closeMarked(bedtime, at: date, rests: rests ?? [])
        } else if let last = tracking.lastActive {
            closeGap(from: last, at: date, rests: rests ?? [])
        }
    }

    private func closeMarked(_ bedtime: Date, at date: Date, rests: [MotionRest]) {
        if let rest = WakeEvidence.rest(after: bedtime, in: rests) {
            finish(bedtime: bedtime, rest: rest)
            return
        }
        let wake = min(tracking.wakeProbe ?? date, date)
        let late = tracking.wakeProbe == nil && SessionRecovery.isLate(
            date,
            after: bedtime,
            sessions: sessions,
            goalHours: prefs.goalHours
        )
        if isMorning(wake, after: bedtime), !late {
            finish(bedtime: bedtime, wake: wake, source: .pickup, basis: .marked)
            return
        }
        let recovery = late
            ? SessionRecovery.estimate(
                bedtime: bedtime,
                now: date,
                sessions: sessions,
                goalHours: prefs.goalHours
            )
            : SessionRecovery.resolve(
                bedtime: bedtime,
                now: date,
                sessions: sessions,
                goalHours: prefs.goalHours
            )
        switch recovery {
        case .closed(let usual):
            finish(bedtime: bedtime, wake: usual, source: .pickup, basis: .estimate)
        case .discarded:
            // A press left running for days was a mistake, not a sleep:
            // nothing is invented for it.
            discardRunning()
        case .none:
            // The sleep is still running, so the phone being on now is a
            // waking inside it rather than the pickup that ends it.
            if wake.timeIntervalSince(bedtime) >= 30 * 60 { noteAwake(wake) }
        }
    }

    /// The gap between two times the app was in use. This only stands in for
    /// motion history: the app being closed says little about when anyone slept.
    private func closeGap(from last: Date, at date: Date, rests: [MotionRest]) {
        let seen = rests.contains { rest in
            rest.end > last && rest.start < date && !stillAsleep(rest, at: date)
                && SessionRules.session(from: rest)?.kind == .night
        }
        if seen {
            // Motion has the night itself. The wakings stay until it is filed.
            tracking.lastActive = date
            tracking.wakeProbe = nil
            saveTracking()
            return
        }

        let wake = min(tracking.wakeProbe ?? date, date)
        if tracking.wakeProbe == nil,
           SessionRecovery.isLate(date, after: last, sessions: sessions, goalHours: prefs.goalHours) {
            // Opened long after the morning. The usual wake is a fair reading of
            // it once there is one; before that Now offers a window to accept.
            guard
                Stats.typicalBedtime(sessions) != nil,
                case .closed(let usual) = SessionRecovery.estimate(
                    bedtime: last,
                    now: date,
                    sessions: sessions,
                    goalHours: prefs.goalHours
                ),
                var night = gapSession(from: last, to: usual)
            else { return }
            night.basis = .estimate
            closeGap(with: night, at: date)
            return
        }

        guard let night = gapSession(from: last, to: wake) else {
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
        closeGap(with: night, at: date)
    }

    private func closeGap(with night: SleepSession, at date: Date) {
        let marks = tracking.awake
        tracking.lastActive = date
        tracking.wakeProbe = nil
        tracking.awake = []
        saveTracking()
        insert(PhoneUse.applying(marks, to: night))
    }

    /// A night the phone has not finished: opened at 03:00, the stillness so
    /// far is not a short night, it is the first half of one.
    private func stillAsleep(_ rest: MotionRest, at date: Date) -> Bool {
        guard !rest.closed, !WakeWindow.isMorning(date, sessions: sessions) else { return false }
        return SessionRules.session(from: rest)?.kind == .night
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
        guard date.timeIntervalSince(clock()) <= 60 else { return }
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
    private func finish(bedtime: Date, wake: Date, source: SleepSource, basis: SleepBasis?) {
        let marks = tracking.awake
        discardRunning()
        insert(
            PhoneUse.applying(
                marks,
                to: SleepSession(bedtime: bedtime, wake: wake, source: source, basis: basis)
            )
        )
    }

    /// The same, from the rest motion saw after the button was pressed. The
    /// bedtime stays the one that was pressed, and a long stretch on the phone
    /// before it went still was not sleep.
    private func finish(bedtime: Date, rest: MotionRest) {
        let marks = tracking.awake
        discardRunning()
        var stages = rest.awake.map { Stage(kind: .awake, start: $0.start, end: $0.end) }
        if rest.start.timeIntervalSince(bedtime) >= 30 * 60 {
            stages.append(Stage(kind: .awake, start: bedtime, end: rest.start))
        }
        let session = SleepSession(
            bedtime: bedtime,
            wake: rest.end,
            source: .pickup,
            stages: stages,
            basis: .marked
        )
        insert(PhoneUse.applying(marks, to: session))
    }

    /// Clears the live session without recording anything for it.
    private func discardRunning() {
        tracking.bedtime = nil
        tracking.wakeProbe = nil
        tracking.awake = []
        saveTracking()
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
        if let issue = draft.validate(in: sessions, now: clock()) {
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
            if corrected {
                entry.source = .manual
            } else {
                entry.basis = existing.basis
            }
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
        let today = calendar.startOfDay(for: clock())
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
        await reread()
    }

    /// The announcement for a night recorded while the app was closed.
    func setMorningSummary(_ enabled: Bool) async {
        prefs.morningSummary = enabled
        write(prefs, "prefs.json")
        guard enabled else { return }
        guard await notifier.request() else {
            // A switch must not stay on for something the phone has refused.
            prefs.morningSummary = false
            write(prefs, "prefs.json")
            return
        }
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

    /// Turning detection on asks the phone for access, then reads the week it
    /// already remembers. A refusal is kept as a refusal, not as a preference:
    /// if access is granted later in the phone's settings, detection starts.
    func setMotionRead(_ enabled: Bool) async {
        load()
        prefs.motionRead = enabled
        write(prefs, "prefs.json")
        guard enabled, await ensureMotion() else { return }
        await refresh()
    }

    // MARK: - Inserting

    /// A detected or marked session, written straight away.
    private func insert(_ session: SleepSession) {
        guard let filed = absorb(session) else { return }
        saveSessions()
        mirror(filed)
    }

    /// A session that changed, and whether the log had it before.
    private struct Filed {
        var session: SleepSession
        var isNew: Bool
    }

    /// Files a session among the others without saving. When it is another view
    /// of one that is already there — motion and a probe often see the same
    /// rest — the two become one, which keeps its identity. Shorter detections
    /// lying inside the result were pieces of it, so they go: a night must not
    /// be counted beside its own first half. Returns nothing if nothing changed.
    private func absorb(_ session: SleepSession) -> Filed? {
        let covering = SessionRules.covering(session, in: sessions)
        let typed = covering.filter { $0.source == .manual && $0.reviewed }
        guard let existing = SessionRules.matching(session, in: typed.isEmpty ? covering : typed) else {
            sessions.append(session)
            return Filed(session: session, isNew: true)
        }

        var merged = SleepMerge.adopting(existing, session)
        let pieces = covering.filter { piece in
            piece.id != existing.id && piece.source == .pickup
                && SessionRules.overlap(piece, merged) >= piece.window * 0.5
        }
        if merged.source != .manual, merged.note.isEmpty {
            merged.note = pieces.first { !$0.note.isEmpty }?.note ?? ""
        }
        guard merged != existing || !pieces.isEmpty else { return nil }

        for piece in pieces { syncDeleted(piece.id, source: piece.source) }
        let gone = Set(pieces.map(\.id))
        sessions.removeAll { gone.contains($0.id) }
        if let index = sessions.firstIndex(where: { $0.id == existing.id }) {
            sessions[index] = merged
        }
        return Filed(session: merged, isNew: false)
    }

    /// Keeps the copy in Health the same as the one just filed.
    private func mirror(_ filed: Filed) {
        if filed.isNew {
            writeToHealth(filed.session)
        } else {
            syncEdited(filed.session)
        }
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
        if let lastImport, clock().timeIntervalSince(lastImport) < 600 { return }
        guard await ensureAccess() else {
            // Keep the switch honest in this launch, not only the next one.
            syncSensorState()
            return
        }
        importing = true
        defer { importing = false }

        let start = Calendar.current.date(byAdding: .day, value: -120, to: clock()) ?? clock()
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
            _ = absorb(session)
        }
        lastImport = clock()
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

    /// The rests in the seven days of history iOS keeps, or nothing when it
    /// cannot be read. This never asks for access: a permission prompt belongs
    /// to a button that says what it is for, not to a launch.
    private func readMotion() async -> [MotionRest]? {
        guard prefs.motionRead else { return nil }
        motion = motions.state
        guard motion == .granted else { return nil }
        let end = now
        let rests = try? await motions.rests(
            from: end.addingTimeInterval(-7 * 24 * 3600),
            to: end,
            usualBed: Stats.typicalBedtime(sessions)
        )
        // A rest the history only has the end of would be a night cut short.
        return rests?.filter { !$0.clipped }
    }

    /// Reads the history again after a setting changed what is wanted from it.
    private func reread() async {
        now = clock()
        guard let rests = await readMotion() else { return }
        record(rests, at: now)
    }

    /// Files what motion saw. Nights are recorded; a daytime rest is a question,
    /// so a day of short checks asks one thing at most and fills nothing in.
    private func record(_ rests: [MotionRest], at date: Date) {
        var filed: [Filed] = []
        var questions: [SleepSession] = []
        for rest in rests.sorted(by: { $0.start < $1.start }) {
            guard !overlapsLive(rest), !stillAsleep(rest, at: date) else { continue }
            guard let (session, certain) = reading(rest), !isIgnored(session) else { continue }
            guard certain else {
                questions.append(session)
                continue
            }
            if let change = absorb(PhoneUse.applying(tracking.awake, to: session)) {
                filed.append(change)
            }
            if tracking.awake.contains(where: { $0.at < session.wake }) {
                tracking.awake.removeAll { $0.at < session.wake }
                saveTracking()
            }
        }
        if !filed.isEmpty {
            saveSessions()
            for change in filed { mirror(change) }
        }
        offerNap(from: questions, now: date)
    }

    /// What a rest was, and whether the phone alone is enough to say so.
    private func reading(_ rest: MotionRest) -> (session: SleepSession, certain: Bool)? {
        if let session = SessionRules.session(from: rest) {
            return (session, session.kind == .night)
        }
        guard let session = SessionRules.daySleep(from: rest), !hasNight(on: session.day) else {
            // Somebody who slept last night did not also sleep through the
            // working day: that is a phone on a desk.
            return nil
        }
        return (session, SessionRules.isHabitual(session, in: sessions))
    }

    /// Whether a day already has a night long enough to have been its sleep.
    private func hasNight(on day: Date) -> Bool {
        sessions.contains { $0.kind == .night && $0.day == day && $0.asleep >= SessionRules.mainSleep }
    }

    /// Asks about the longest daytime rest of the last day or so, at most once
    /// per day. The offer is not a session: nothing reaches the log, totals,
    /// trends or Health until it is accepted.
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

        if let current = tracking.napOffer, current.day >= best.day {
            // A day already asked about keeps its answer: accepting, refusing
            // or ignoring the question must not bring a second one. While it is
            // still open, the same rest may turn out to have gone on longer.
            guard
                !current.settled,
                current.day == best.day,
                SessionRules.overlaps(current.session, best),
                best.window > current.window
            else { return }
        }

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

    // MARK: - Deletions, undo, and refused sensors

    /// Whether an automatically detected record of this window is one the user
    /// deleted. Both imports ask before writing, so a deletion survives a
    /// relaunch and the history each sensor keeps.
    func isIgnored(_ candidate: SleepSession) -> Bool {
        // Only the deletion list, never the sessions: this is asked inside an
        // import loop that has appended sessions it has not saved yet.
        if !deletionsLoaded { loadDeletions() }
        let now = clock()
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
            DeletedWindow(
                bedtime: session.bedtime,
                wake: session.wake,
                expires: clock().addingTimeInterval(DeletedWindow.lifetime)
            )
        )
        deletedWindows.removeAll { $0.expires <= clock() }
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

    /// What the phone allows right now.
    private func syncSensorState() {
#if HEALTHKIT
        if prefs.healthRead, health == .denied || health == .unavailable {
            prefs.healthRead = false
            prefs.healthWrite = false
            write(prefs, "prefs.json")
        }
#endif
        // Motion access can come back while the app is closed, so what the
        // phone allows is read each time and never written over the preference.
        motion = motions.state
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
