import SwiftUI
import UIKit

/// A session about to be typed in, and the day it belongs to.
struct NewSession: Identifiable, Hashable {
    let day: Date
    let kind: SessionKind

    var id: String { "\(kind.rawValue)-\(day.timeIntervalSince1970)" }
}

struct NowView: View {
    @EnvironmentObject private var store: Store
    @State private var showSettings = false
    @State private var editing: NightRef?
    @State private var adding: NewSession?
    @ScaledMetric(relativeTo: .largeTitle) private var displaySize: CGFloat = 50
    @ScaledMetric(relativeTo: .largeTitle) private var ringBase: CGFloat = 248

    var body: some View {
        ZStack(alignment: .bottom) {
            NightSky()
            ScrollView {
                VStack(spacing: 24) {
                    header
                    if let issue = store.storageIssue {
                        StorageNotice(text: issue.message)
                    }
                    if !store.sleeping {
                        question
                    }
                    ring
                    sleepButton
                    todayCard
                    if !store.sessions.isEmpty {
                        strip
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
            .clearOfStatusBar()

            if let label = store.undoLabel {
                UndoBanner(label: label) { store.undoLastChange() }
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView().environmentObject(store)
        }
        .sheet(item: $editing) { ref in
            NightSheet(nightID: ref.id).environmentObject(store)
        }
        .sheet(item: $adding) { item in
            NightSheet(nightID: nil, day: item.day, kind: item.kind, now: store.now)
                .environmentObject(store)
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.now.formatted(.dateTime.weekday(.wide)))
                    .font(.pickupTitle)
                    .foregroundStyle(Ink.text)
                    .accessibilityAddTraits(.isHeader)
                Text(store.now.formatted(.dateTime.day().month(.wide)))
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
            }
            Spacer()
            Button {
                showSettings = true
            } label: {
                IconFace(symbol: "gearshape.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
    }

    // MARK: - The one thing worth asking about

    /// At most one card asks for something: being able to detect sleep at all
    /// comes first, then what was recorded, then what might have been sleep.
    @ViewBuilder
    private var question: some View {
        if store.detection == .notAsked {
            AskCard(
                symbol: "wand.and.stars",
                title: "Let your phone find your sleep",
                message: "It already keeps a week of motion history: when it lay still, and when you picked it up. With access to that, your nights are filled in even if you don't open Pickup for days. Nothing leaves this phone."
            ) {
                ButtonPair {
                    PillButton(title: "Turn on", primary: true) {
                        Task { await store.setMotionRead(true) }
                    }
                    PillButton(title: "Not now") {
                        Task { await store.setMotionRead(false) }
                    }
                }
            }
        } else if store.detection == .denied && store.prefs.motionRead {
            AskCard(
                symbol: "wand.and.stars",
                title: "Sleep can't be found by itself",
                message: "Motion access is off for Pickup. Until it is on, times are only a guess from when you open the app."
            ) {
                ButtonPair {
                    PillButton(title: "Open Settings", primary: true) { PhoneSettings.open() }
                    PillButton(title: "Leave it off") {
                        Task { await store.setMotionRead(false) }
                    }
                }
            }
        } else if let session = store.pendingReview {
            reviewCard(session)
        } else if let offer = store.napOffer {
            offerCard(offer)
        }
    }

    /// A session the app recorded on its own, how it knows, and the two things
    /// worth doing about it. An estimate leads with correcting it.
    private func reviewCard(_ session: SleepSession) -> some View {
        let guessed = session.source == .pickup && session.basis == .estimate
        let others = store.addedWhileAway.count
        return AskCard(
            symbol: session.kind.symbol,
            title: reviewTitle(session, guessed: guessed),
            times: "\(Fmt.span(session.bedtime, session.wake)), \(Fmt.duration(session.asleep)) asleep",
            message: Provenance.explain(session)
        ) {
            ButtonPair {
                PillButton(title: "Looks right", primary: !guessed) {
                    store.markReviewed(session.id)
                    Feedback.tap(store.prefs.haptics)
                }
                PillButton(title: "Adjust", primary: guessed) {
                    editing = NightRef(id: session.id)
                }
            }
            if others > 0 {
                Button {
                    store.markReviewed(session.id)
                    store.markAllReviewed()
                    Feedback.success(store.prefs.haptics)
                } label: {
                    Text("Accept this and \(others) earlier")
                        .font(.pickupLabel)
                        .foregroundStyle(Ink.accent)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: Layout.minTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func reviewTitle(_ session: SleepSession, guessed: Bool) -> String {
        let kind = session.kind.title
        return guessed ? "\(kind) estimated" : "\(kind) recorded"
    }

    /// A still phone by day is not proof of sleep, so it is asked about once
    /// and nothing is counted until the answer.
    private func offerCard(_ offer: SleepSession) -> some View {
        AskCard(
            symbol: offer.kind.symbol,
            title: "Were you asleep?",
            times: "\(Fmt.span(offer.bedtime, offer.wake)), \(Fmt.duration(offer.asleep))",
            message: "Your phone lay still, but that could also be a desk. It only counts if you say so."
        ) {
            ButtonPair {
                PillButton(title: "Yes, add it", primary: true) { accept(offer) }
                PillButton(title: "No") { store.dismissNapOffer() }
            }
        }
    }

    // MARK: - The day so far

    private var ring: some View {
        SleepRing(progress: progress, gradient: short ? Glow.dawn : Glow.sleep)
            .overlay {
                VStack(spacing: 6) {
                    Text(ringValue)
                        .font(.system(size: displaySize, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Ink.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.35)
                        .contentTransition(.numericText())
                    Text(ringCaption)
                        .font(.pickupLabel)
                        .foregroundStyle(Ink.dim)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                }
                .padding(.horizontal, 30)
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: min(ringBase, 330))
            .padding(8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ringSummary)
    }

    private var ringValue: String {
        if store.sleeping { return Fmt.duration(store.elapsed) }
        return todayAsleep > 0 ? Fmt.duration(todayAsleep) : "0h"
    }

    private var ringCaption: String {
        if let bedtime = store.tracking.bedtime { return "since \(Fmt.clock(bedtime))" }
        return "of your \(Fmt.goal(store.prefs.goalHours)) goal"
    }

    private var ringSummary: String {
        if store.sleeping { return "Sleeping for \(ringValue), \(ringCaption)" }
        if todayAsleep > 0 { return "Slept \(ringValue) \(ringCaption)" }
        return "No sleep recorded today. Goal \(Fmt.goal(store.prefs.goalHours))"
    }

    /// The ring is the day, naps included, until a new sleep starts: then it is
    /// that sleep alone, which belongs to the day it will end on.
    private var progress: Double {
        let goal = store.prefs.goalHours * 3600
        guard goal > 0 else { return 0 }
        return min(1, (store.sleeping ? store.elapsed : todayAsleep) / goal)
    }

    /// Well under the goal, in the colour the bars below use for the same thing.
    private var short: Bool {
        !store.sleeping && todayAsleep > 0 && todayAsleep / 3600 < store.prefs.goalHours - 1.5
    }

    private var sleepButton: some View {
        VStack(spacing: 10) {
            Button {
                store.toggleSleep()
            } label: {
                Label(buttonTitle, systemImage: buttonSymbol)
                    .font(.pickupBody)
                    .foregroundStyle(buttonInk)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 56)
                    .background {
                        if store.justStarted {
                            Capsule().fill(Ink.control)
                        } else if store.sleeping {
                            Capsule().fill(Glow.dawn)
                        } else {
                            Capsule().fill(Glow.sleep)
                        }
                    }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            if let buttonNote {
                Text(buttonNote)
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var buttonTitle: String {
        if store.justStarted { return "Cancel" }
        return store.sleeping ? "I'm awake" : "Going to sleep"
    }

    private var buttonSymbol: String {
        if store.justStarted { return "xmark" }
        return store.sleeping ? "sunrise.fill" : "moon.fill"
    }

    private var buttonInk: Color {
        if store.justStarted { return Ink.text }
        return store.sleeping ? Color(hex: Palette.dawnInk) : Ink.onAccent
    }

    /// What the button does that its name does not say.
    private var buttonNote: String? {
        if store.justStarted { return "Good night. Under 20 minutes nothing is recorded." }
        if store.sleeping { return nil }
        return store.detection == .on ? "Optional. Your phone finds your nights without it." : nil
    }

    private var todayCard: some View {
        let entries = store.sessionsOn(store.now)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle("Today")
                addMenu
            }
            // The menu is a full target, taller than the title beside it.
            .padding(.vertical, -9)

            if entries.isEmpty {
                Text(emptyToday)
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) {
                    ForEach(entries) { session in
                        SessionRow(session: session) {
                            editing = NightRef(id: session.id)
                        }
                    }
                }
            }

            if !store.sleeping, !entries.contains(where: { $0.kind == .night }) {
                nightHelper
            }

            if let day = missingYesterday {
                gapRow(day)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .card()
    }

    private var addMenu: some View {
        Menu {
            Button {
                adding = NewSession(day: store.now, kind: .night)
            } label: {
                Label("Night", systemImage: SessionKind.night.symbol)
            }
            Button {
                adding = NewSession(day: store.now, kind: .nap)
            } label: {
                Label("Nap", systemImage: SessionKind.nap.symbol)
            }
        } label: {
            Label("Add", systemImage: "plus")
                .font(.pickupLabel)
                .foregroundStyle(Ink.accent)
                .frame(minWidth: Layout.minTarget, minHeight: Layout.minTarget, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Add a session")
    }

    private var emptyToday: String {
        if store.sleeping { return "This sleep appears here once you are awake." }
        if store.detection == .off {
            return "Nothing recorded yet. Finding sleep automatically is off; you can turn it on in Settings."
        }
        return "Nothing recorded yet."
    }

    /// The day still owes a night. Offer the one the app would have guessed, and
    /// the editor for anything else.
    @ViewBuilder
    private var nightHelper: some View {
        if let suggestion = store.suggestion(kind: .night, day: store.now) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Slept \(Fmt.span(suggestion.bedtime, suggestion.wake))? \(suggestion.reason)")
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
                ButtonPair {
                    PillButton(title: "Add this night") { add(suggestion) }
                    PillButton(title: "Other times") {
                        adding = NewSession(day: store.now, kind: .night)
                    }
                }
            }
        }
    }

    private func gapRow(_ day: Date) -> some View {
        Button {
            adding = NewSession(day: day, kind: .night)
        } label: {
            HStack(spacing: 8) {
                Text("Yesterday has no night")
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
                Spacer(minLength: 6)
                Text("Add it")
                    .font(.pickupLabel)
                    .foregroundStyle(Ink.accent)
            }
            .frame(minHeight: Layout.minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var strip: some View {
        let recent = Stats.dayTotals(store.sessions, days: 14, now: store.now)
        let average = Stats.dailyAverage(store.sessions, days: 14, now: store.now)
        return VStack(alignment: .leading, spacing: 14) {
            SectionTitle(
                "Last 14 days",
                trailing: recent.isEmpty ? nil : "\(Fmt.duration(average)) a day"
            )
            NightStrip(days: recent, goal: store.prefs.goalHours, now: store.now)
                .frame(height: 84)
            Text("The line is your \(Fmt.goal(store.prefs.goalHours)) goal.")
                .font(.pickupCaption)
                .foregroundStyle(Ink.faded)
        }
        .padding(16)
        .card()
    }

    // MARK: - Values

    /// Yesterday, when it has no night and the log had already begun.
    private var missingYesterday: Date? {
        let calendar = Calendar.current
        guard
            let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: store.now)),
            store.sessions.contains(where: { $0.day < yesterday })
        else { return nil }
        return store.missingDays(back: 2).first { calendar.isDate($0, inSameDayAs: yesterday) }
    }

    private var todayAsleep: TimeInterval {
        store.sessionsOn(store.now).reduce(0) { $0 + $1.asleep }
    }

    // MARK: - Actions

    /// One tap on the offered rest. A rest that no longer fits, because it
    /// overlaps a night, opens the editor on that day instead of doing nothing.
    private func accept(_ offer: SleepSession) {
        switch store.acceptNapOffer() {
        case .saved?:
            Feedback.success(store.prefs.haptics)
        default:
            adding = NewSession(day: offer.day, kind: offer.kind)
        }
    }

    /// One tap on the suggested window. If the guess has gone stale by the time
    /// it is tapped, the editor opens on it instead of the tap doing nothing.
    private func add(_ suggestion: SleepSuggestion) {
        switch store.save(NightDraft(suggestion: suggestion)) {
        case .saved:
            Feedback.success(store.prefs.haptics)
        case .conflict, .invalid:
            adding = NewSession(day: suggestion.wake, kind: suggestion.kind)
        }
    }
}

/// Pickup's page in the phone's own settings, where a refused permission is
/// changed.
enum PhoneSettings {
    @MainActor
    static func open() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
