import Foundation
import UIKit

enum HealthState: String, Sendable {
    case unknown
    case granted
    case denied
    case unavailable
}

/// Owns every night on the device and decides how a night is measured:
/// a marked bedtime, the gap between two pickups, or Health when it knows better.
@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    @Published private(set) var nights: [SleepNight] = []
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
    private var loaded = false
    private var importing = false
    private var importingMotion = false
    private var lastImport: Date?
    private var lastMotion: Date?

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        folder = base.appendingPathComponent("Pickup", isDirectory: true)
    }

    // MARK: - Reading

    var sleeping: Bool { tracking.bedtime != nil }

    var elapsed: TimeInterval {
        guard let bedtime = tracking.bedtime else { return 0 }
        return max(0, now.timeIntervalSince(bedtime))
    }

    var lastNight: SleepNight? { nights.first }

    func night(_ id: UUID) -> SleepNight? { nights.first { $0.id == id } }

    func night(for day: Date) -> SleepNight? {
        nights.first { Calendar.current.isDate($0.day, inSameDayAs: day) }
    }

    // MARK: - Lifecycle

    func load() {
        guard !loaded else { return }
        loaded = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        nights = read([SleepNight].self, "nights.json") ?? []
        prefs = read(Preferences.self, "prefs.json") ?? Preferences()
        tracking = read(Tracking.self, "tracking.json") ?? Tracking()
        motion = motions.state
        sortNights()
    }

    func refresh() async {
        load()
        now = Date()
#if HEALTHKIT
        if prefs.healthRead {
            await importHealth()
        }
#endif
        await closeIfNeeded(at: now)
        if prefs.motionRead {
            await importMotion()
        }
        PickupTask.schedule(at: Probe.next(from: now, nights: nights))
    }

    func tick(_ date: Date) {
        now = date
    }

    func noteBackground() {
        load()
        tracking.lastActive = Date()
        saveTracking()
        PickupTask.schedule(at: Probe.next(from: Date(), nights: nights))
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
            let wake = max(picked, bedtime.addingTimeInterval(60))
            tracking.bedtime = nil
            tracking.wakeProbe = nil
            saveTracking()
            let night = SleepNight(bedtime: bedtime, wake: wake, source: .manual)
            Task { await insert(night) }
            Feedback.success(prefs.haptics)
        } else {
            tracking.bedtime = Date()
            tracking.wakeProbe = nil
            saveTracking()
            Feedback.tap(prefs.haptics)
        }
    }

    private func closeIfNeeded(at date: Date) async {
        if let bedtime = tracking.bedtime {
            let wake = min(tracking.wakeProbe ?? date, date)
            guard isMorning(wake, after: bedtime) else { return }
            tracking.bedtime = nil
            tracking.wakeProbe = nil
            saveTracking()
            await insert(SleepNight(bedtime: bedtime, wake: wake, source: .manual))
            return
        }

        guard let last = tracking.lastActive else { return }
        let wake = min(tracking.wakeProbe ?? date, date)
        guard let night = gapNight(from: last, to: wake) else {
            if tracking.wakeProbe != nil {
                tracking.wakeProbe = nil
                saveTracking()
            }
            return
        }
        tracking.lastActive = date
        tracking.wakeProbe = nil
        saveTracking()
        await insert(night)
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

    /// A night without a marked bedtime: the phone was put down, then picked up.
    private func gapNight(from start: Date, to end: Date) -> SleepNight? {
        let gap = end.timeIntervalSince(start)
        guard gap >= 3 * 3600, gap <= 16 * 3600 else { return nil }
        let calendar = Calendar.current
        let started = calendar.component(.hour, from: start)
        let ended = calendar.component(.hour, from: end)
        guard started >= 20 || started <= 5 else { return nil }
        guard ended >= 4 else { return nil }
        guard night(for: end) == nil else { return nil }
        return SleepNight(bedtime: start, wake: end, source: .pickup)
    }

    // MARK: - Editing

    func update(_ night: SleepNight) {
        guard let index = nights.firstIndex(where: { $0.id == night.id }) else { return }
        nights[index] = night
        saveNights()
        syncEdited(night)
    }

    func delete(_ id: UUID) {
        let source = nights.first { $0.id == id }?.source
        nights.removeAll { $0.id == id }
        saveNights()
        syncDeleted(id, source: source)
    }

    func setBedtime(_ id: UUID, to time: Date) {
        guard let night = night(id) else { return }
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        let day = calendar.startOfDay(for: night.wake)
        var resolved: Date?
        for offset in [-1, 0, -2, 1] {
            guard
                let base = calendar.date(byAdding: .day, value: offset, to: day),
                let candidate = calendar.date(
                    bySettingHour: parts.hour ?? 0,
                    minute: parts.minute ?? 0,
                    second: 0,
                    of: base
                )
            else { continue }
            let window = night.wake.timeIntervalSince(candidate)
            if window >= 3600, window <= 16 * 3600 {
                resolved = candidate
                break
            }
        }
        guard let bedtime = resolved else { return }
        var updated = night
        let filledWindow = abs(night.asleep - night.window) < 120
        updated.bedtime = bedtime
        updated.asleep = filledWindow ? updated.window : min(night.asleep, updated.window)
        update(updated)
    }

    func setWake(_ id: UUID, to time: Date) {
        guard let night = night(id) else { return }
        let calendar = Calendar.current
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        let day = calendar.startOfDay(for: night.wake)
        var resolved: Date?
        for offset in [0, 1, -1, 2] {
            guard
                let base = calendar.date(byAdding: .day, value: offset, to: day),
                let candidate = calendar.date(
                    bySettingHour: parts.hour ?? 0,
                    minute: parts.minute ?? 0,
                    second: 0,
                    of: base
                )
            else { continue }
            let window = candidate.timeIntervalSince(night.bedtime)
            if window >= 3600, window <= 16 * 3600 {
                resolved = candidate
                break
            }
        }
        guard let wake = resolved else { return }
        var updated = night
        let filledWindow = abs(night.asleep - night.window) < 120
        updated.wake = wake
        updated.asleep = filledWindow ? updated.window : min(night.asleep, updated.window)
        update(updated)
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

    private func insert(_ night: SleepNight) async {
        let existing = nights.first { Calendar.current.isDate($0.day, inSameDayAs: night.day) }
        let merged = existing.map { SleepMerge.merge($0, night) } ?? night

        if let existing, let index = nights.firstIndex(where: { $0.id == existing.id }) {
            nights[index] = merged
        } else {
            nights.append(merged)
        }
        saveNights()

        writeToHealth(merged)
    }

    /// Health mirrors only the nights this app recorded; another device's
    /// samples are never rewritten or deleted.
    private func writeToHealth(_ night: SleepNight) {
#if HEALTHKIT
        guard night.source != .health, prefs.healthWrite else { return }
        Task {
            guard await ensureAccess() else { return }
            try? await client.write(night)
        }
#endif
    }

#if HEALTHKIT
    private var healthWork: [UUID: Task<Void, Never>] = [:]

    /// Date pickers deliver a value per tick, so Health is updated once the
    /// edit settles rather than on every change.
    private func syncEdited(_ night: SleepNight) {
        guard night.source != .health, prefs.healthWrite else { return }
        healthWork[night.id]?.cancel()
        healthWork[night.id] = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            guard await ensureAccess() else { return }
            try? await client.remove(night.id)
            try? await client.write(night)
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
    private func syncEdited(_ night: SleepNight) {}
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
        guard let fetched = try? await client.nights(since: start) else { return }

        for item in fetched {
            let night = SleepNight(
                bedtime: item.bedtime,
                wake: item.wake,
                asleep: item.asleep,
                source: .health,
                stages: item.stages
            )
            if let index = nights.firstIndex(where: { Calendar.current.isDate($0.day, inSameDayAs: night.day) }) {
                nights[index] = SleepMerge.merge(nights[index], night)
            } else {
                nights.append(night)
            }
        }
        lastImport = Date()
        saveNights()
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
            guard !overlapsLive(rest), let night = motionNight(rest) else { continue }
            if let index = nights.firstIndex(where: { Calendar.current.isDate($0.day, inSameDayAs: night.day) }) {
                let merged = SleepMerge.merge(nights[index], night)
                guard merged != nights[index] else { continue }
                nights[index] = merged
            } else {
                nights.append(night)
            }
            changed = true
        }
        if changed { saveNights() }
    }

    private func overlapsLive(_ rest: MotionRest) -> Bool {
        guard let bedtime = tracking.bedtime else { return false }
        return rest.end > bedtime
    }

    /// The phone spent the night still: put down in the evening, picked up in
    /// the morning. Short daytime rests are deliberately ignored.
    private func motionNight(_ rest: MotionRest) -> SleepNight? {
        let gap = rest.duration
        guard gap >= 3 * 3600, gap <= 10 * 3600 else { return nil }
        let calendar = Calendar.current
        let started = calendar.component(.hour, from: rest.start)
        let ended = calendar.component(.hour, from: rest.end)
        guard started >= 20 || started <= 3 else { return nil }
        guard ended >= 4, ended <= 15 else { return nil }
        return SleepNight(bedtime: rest.start, wake: rest.end, source: .pickup)
    }

    // MARK: - Persistence

    private func sortNights() {
        nights.sort { $0.wake > $1.wake }
    }

    private func saveNights() {
        sortNights()
        write(nights, "nights.json")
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
