import SwiftUI

struct NowView: View {
    @EnvironmentObject private var store: Store
    @State private var showSettings = false
    @State private var editing: NightRef?
    @State private var adding: NewSession?
    @State private var pulse = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var displaySize: CGFloat = 52
    @ScaledMetric(relativeTo: .largeTitle) private var ringBase: CGFloat = 268

    /// A session being typed in, and the day it belongs to.
    private struct NewSession: Identifiable {
        let day: Date
        let kind: SessionKind

        var id: String { "\(kind.rawValue)-\(day.timeIntervalSince1970)" }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            NightSky()
            ScrollView {
                VStack(spacing: 26) {
                    header
                    if let issue = store.storageIssue {
                        StorageNotice(text: issue.message)
                    }
                    addedForYou
                    napOfferCard
                    ringBlock
                    times
                    actionRow
                    todayCard
                    strip
                }
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)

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
            VStack(alignment: .leading, spacing: 3) {
                Text(Date.now.formatted(.dateTime.weekday(.wide)))
                    .font(.pickupTitle)
                    .foregroundStyle(Ink.text)
                HStack(spacing: 6) {
                    if store.sleeping {
                        Circle()
                            .fill(Ink.positive)
                            .frame(width: 6, height: 6)
                            .opacity(pulse ? 0.25 : 1)
                    }
                    Text(subtitle)
                        .font(.pickupFootnote)
                        .foregroundStyle(Ink.dim)
                }
            }
            Spacer()
            IconButton(symbol: "gearshape.fill", label: "Settings") {
                showSettings = true
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }

    private var subtitle: String {
        if let pending = store.pendingReview {
            return pending.kind == .nap ? "Nap added automatically" : "Night added automatically"
        }
        if store.sleeping, let bedtime = store.tracking.bedtime {
            return Fmt.clock(bedtime)
        }
        return Date.now.formatted(.dateTime.month(.abbreviated).day())
    }

    // MARK: - What the app added on its own

    /// A detected session that has not been accepted or corrected yet, said out
    /// loud with the two things worth doing about it.
    @ViewBuilder
    private var addedForYou: some View {
        if let session = store.pendingReview {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: session.kind.symbol)
                        .font(.pickupMicro)
                        .foregroundStyle(Ink.accent)
                    Text(addedTitle(session))
                        .font(.pickupLabel)
                        .foregroundStyle(Ink.text)
                    Spacer(minLength: 0)
                }
                Text("\(Fmt.span(session.bedtime, session.wake)) · \(Fmt.duration(session.asleep))")
                    .font(.pickupFootnote)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
                Text(addedReason(session))
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.faded)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    bannerButton("Adjust", symbol: "slider.horizontal.3", primary: true) {
                        editing = NightRef(id: session.id)
                    }
                    bannerButton("Looks right", symbol: "checkmark", primary: false) {
                        store.markReviewed(session.id)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .card()
        }
    }

    private func addedTitle(_ session: SleepSession) -> String {
        if session.source == .health {
            return session.kind == .nap ? "Nap from Apple Health" : "Night from Apple Health"
        }
        return session.kind == .nap ? "Nap added for you" : "Night added for you"
    }

    private func addedReason(_ session: SleepSession) -> String {
        switch session.source {
        case .health:
            return "Apple Health already had this sleep. Keep it, or correct the times."
        case .pickup:
            if session.awake >= 10 * 60 {
                return "Recorded from your phone, with \(Fmt.duration(session.awake)) awake inside. Keep it, or correct the times."
            }
            return "The app recorded this from your phone. Keep it, or correct the times."
        case .manual:
            return "Typed in by you."
        }
    }

    private func bannerButton(
        _ title: String,
        symbol: String,
        primary: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.pickupMicro)
                Text(title)
                    .font(.pickupBody)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(primary ? Ink.onAccent : Ink.text)
            .frame(maxWidth: .infinity)
            .frame(minHeight: Layout.minTarget)
            .background {
                if primary {
                    Glow.sleep
                } else {
                    Ink.surface.opacity(0.6)
                }
            }
            .clipShape(Capsule())
            .overlay {
                if !primary {
                    Capsule().stroke(Ink.line, lineWidth: 1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - A rest the app will not call a nap on its own

    /// A still phone by day is not proof of sleep. The rest is offered once,
    /// with the two answers that settle it, and nothing is counted until then.
    @ViewBuilder
    private var napOfferCard: some View {
        if let offer = store.napOffer {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: SessionKind.nap.symbol)
                        .font(.pickupMicro)
                        .foregroundStyle(Ink.accent)
                    Text("Possible nap")
                        .font(.pickupLabel)
                        .foregroundStyle(Ink.text)
                    Spacer(minLength: 0)
                }
                Text("\(Fmt.span(offer.bedtime, offer.wake)) · \(Fmt.duration(offer.asleep))")
                    .font(.pickupFootnote)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
                Text("The phone was still. Add it if you slept, or say no and that day is not asked about again.")
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.faded)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    bannerButton("Add nap", symbol: "plus", primary: true) {
                        addNap(offer)
                    }
                    bannerButton("No thanks", symbol: "xmark", primary: false) {
                        store.dismissNapOffer()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .card()
        }
    }

    // MARK: - The day so far

    private var ringBlock: some View {
        ZStack {
            SleepRing(
                progress: progress,
                gradient: store.sleeping ? Glow.sleep : Glow.dawn
            )
            .frame(width: ringDiameter, height: ringDiameter)

            VStack(spacing: 10) {
                Text(value)
                    .font(.system(size: displaySize, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.35)
                    .contentTransition(.numericText())
                Text(label)
                    .font(.pickupMicro)
                    .tracking(2.2)
                    .foregroundStyle(Ink.faded)
            }
            .padding(.horizontal, 28)
        }
        .padding(.top, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ringSummary)
    }

    private var ringSummary: String {
        if store.sleeping {
            return "Sleeping. \(Fmt.duration(todayAsleep)) recorded today"
        }
        if todayAsleep > 0 {
            return "Slept \(Fmt.duration(todayAsleep)) of your \(Fmt.goal(store.prefs.goalHours)) goal today"
        }
        return "No sleep yet today. Goal \(Fmt.goal(store.prefs.goalHours))"
    }

    private var ringDiameter: CGFloat { min(ringBase, 360) }

    @ViewBuilder
    private var times: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                pills
            }
        } else {
            HStack(spacing: 10) {
                pills
            }
        }
    }

    /// The two numbers the day is about, each of them a way into the editor.
    @ViewBuilder
    private var pills: some View {
        let entries = todaySessions
        timePill(
            symbol: "moon.fill",
            title: "Bed",
            value: store.sleeping
                ? store.tracking.bedtime.map(Fmt.clock)
                : entries.first.map { Fmt.clock($0.bedtime) },
            session: store.sleeping ? nil : entries.first
        )
        timePill(
            symbol: "sunrise.fill",
            title: "Wake",
            value: store.sleeping ? nil : entries.last.map { Fmt.clock($0.wake) },
            session: store.sleeping ? nil : entries.last
        )
    }

    private func timePill(symbol: String, title: String, value: String?, session: SleepSession?) -> some View {
        Button {
            guard let session else { return }
            editing = NightRef(id: session.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.faded)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.pickupMicro)
                        .tracking(1.2)
                        .foregroundStyle(Ink.faded)
                    Text(value ?? "—")
                        .font(.pickupLabel)
                        .monospacedDigit()
                        .foregroundStyle(value == nil ? Ink.faded : Ink.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(minHeight: Layout.minTarget)
            .background(Ink.surface.opacity(0.4), in: Capsule())
            .overlay(Capsule().stroke(Ink.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(session == nil)
        .accessibilityLabel("\(title) time")
        .accessibilityValue(value ?? "not recorded")
        .accessibilityHint(session == nil ? "" : "Adjust this session")
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button {
                store.toggleSleep()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: store.sleeping ? "sunrise.fill" : "moon.fill")
                        .font(.pickupHeadline)
                    Text(store.sleeping ? "Wake" : "Sleep")
                        .font(.pickupBody)
                }
                .foregroundStyle(store.sleeping ? Color(hex: Palette.dawnInk) : Ink.onAccent)
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background {
                    if store.sleeping {
                        Glow.dawn
                    } else {
                        Glow.sleep
                    }
                }
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            if !store.sleeping {
                IconButton(symbol: SessionKind.nap.symbol, label: "Add a nap", diameter: 56) {
                    adding = NewSession(day: store.now, kind: .nap)
                }
            }

            if let last = store.lastSession, !store.sleeping {
                IconButton(symbol: "slider.horizontal.3", label: "Adjust your last session", diameter: 56) {
                    editing = NightRef(id: last.id)
                }
            } else if !store.sleeping {
                IconButton(symbol: "plus", label: "Add a night", diameter: 56) {
                    adding = NewSession(day: store.now, kind: .night)
                }
            }
        }
    }

    /// Today's sessions in the order they happened, so a nap sits beside the
    /// night it followed instead of hiding inside a daily total.
    private var todayCard: some View {
        let entries = todaySessions
        let total = todayAsleep
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("TODAY")
                    .font(.pickupMicro)
                    .tracking(1.6)
                    .foregroundStyle(Ink.faded)
                Spacer()
                Text(entries.isEmpty && !store.sleeping ? "—" : Fmt.duration(total))
                    .font(.pickupCaption)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
            }

            if entries.isEmpty && !store.sleeping {
                Text("Nothing recorded yet today.")
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if store.sleeping, let bedtime = store.tracking.bedtime {
                    liveRow(bedtime)
                }
                ForEach(entries) { session in
                    sessionRow(session)
                }
            }

            if !hasNightToday && !store.sleeping {
                nightHelper
            }

            if let gap = missingYesterday {
                gapRow(gap)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .card()
    }

    private func sessionRow(_ session: SleepSession) -> some View {
        Button {
            editing = NightRef(id: session.id)
        } label: {
            HStack(spacing: 10) {
                Text(session.source.tag)
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.faded)
                    .frame(minWidth: 34, alignment: .leading)
                Text(Fmt.span(session.bedtime, session.wake))
                    .font(.pickupFootnote)
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if session.kind == .nap {
                    Text("nap")
                        .font(.pickupMicro)
                        .foregroundStyle(Ink.faded)
                }
                Spacer(minLength: 6)
                if !session.note.isEmpty {
                    Image(systemName: "note.text")
                        .font(.pickupMicro)
                        .foregroundStyle(Ink.faded)
                }
                Text(Fmt.duration(session.asleep))
                    .font(.pickupFootnote)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
                Text("Adjust")
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.dim)
            }
            .frame(minHeight: Layout.minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(rowLabel(session))
        .accessibilityHint("Adjust these times")
    }

    /// The whole row read as one sentence, so a screen reader says more than
    /// the two clock times and the duration.
    private func rowLabel(_ session: SleepSession) -> String {
        var parts = [
            session.kind == .nap ? "Nap" : "Night",
            Fmt.span(session.bedtime, session.wake),
            "\(Fmt.duration(session.asleep)) asleep"
        ]
        if session.awake >= 10 * 60 { parts.append("\(Fmt.duration(session.awake)) awake") }
        switch session.source {
        case .pickup: parts.append("detected by the app")
        case .health: parts.append("from Apple Health")
        case .manual: parts.append("typed in by you")
        }
        if !session.note.isEmpty { parts.append("has a note") }
        return parts.joined(separator: ", ")
    }

    private func liveRow(_ bedtime: Date) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "moon.fill")
                .font(.pickupMicro)
                .foregroundStyle(Ink.positive)
                .frame(width: 18)
            Text(Fmt.span(bedtime, store.now))
                .font(.pickupFootnote)
                .monospacedDigit()
                .foregroundStyle(Ink.text)
            Spacer(minLength: 6)
            Text(Fmt.duration(store.elapsed))
                .font(.pickupFootnote)
                .monospacedDigit()
                .foregroundStyle(Ink.dim)
        }
        .frame(minHeight: Layout.minTarget)
    }

    /// The day still owes a night. Offer the one the app would have guessed, and
    /// the editor for anything else.
    @ViewBuilder
    private var nightHelper: some View {
        if let suggestion = store.suggestion(kind: .night, day: store.now) {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(Fmt.span(suggestion.bedtime, suggestion.wake)) · \(suggestion.reason)")
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    bannerButton("Add this night", symbol: "plus", primary: true) {
                        add(suggestion)
                    }
                    bannerButton("Adjust", symbol: "slider.horizontal.3", primary: false) {
                        adding = NewSession(day: store.now, kind: .night)
                    }
                }
            }
        } else {
            Text("No night recorded yet. The + button adds one, opening on the best guess the app has.")
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func gapRow(_ day: Date) -> some View {
        Button {
            adding = NewSession(day: day, kind: .night)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "calendar.badge.plus")
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.faded)
                Text("\(day.formatted(.dateTime.weekday(.abbreviated))) had no night")
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.dim)
                Spacer(minLength: 6)
                Text("Add")
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.dim)
            }
            .frame(minHeight: Layout.minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var strip: some View {
        let recent = Stats.dayTotals(store.sessions, days: 14, now: store.now)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("LAST 14")
                    .font(.pickupMicro)
                    .tracking(1.6)
                    .foregroundStyle(Ink.faded)
                Spacer()
                Text(recent.isEmpty ? "—" : Fmt.compact(Stats.dailyAverage(store.sessions, days: 14, now: store.now)))
                    .font(.pickupCaption)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
            }
            NightStrip(days: recent, goal: store.prefs.goalHours)
                .frame(height: 84)
            Text("The line marks your \(Fmt.goal(store.prefs.goalHours)) goal. A dot marks a day with a nap.")
                .font(.pickupMicro)
                .foregroundStyle(Ink.faded)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .card()
    }

    // MARK: - Values

    private var todaySessions: [SleepSession] {
        store.sessionsOn(store.now)
    }

    private var hasNightToday: Bool {
        todaySessions.contains { $0.kind == .night }
    }

    /// Yesterday looked exactly like a day that should carry a night and does not.
    private var missingYesterday: Date? {
        let calendar = Calendar.current
        guard
            let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: store.now))
        else { return nil }
        return store.missingDays(back: 2).first { calendar.isDate($0, inSameDayAs: yesterday) }
    }

    private var todayAsleep: TimeInterval {
        let recorded = todaySessions.reduce(0) { $0 + $1.asleep }
        return recorded + (store.sleeping ? store.elapsed : 0)
    }

    /// The ring is the day, not the session: a nap already slept today counts
    /// towards it, and the session in progress adds its time as it runs.
    private var progress: Double {
        let goal = store.prefs.goalHours * 3600
        guard goal > 0 else { return 0 }
        return min(1, todayAsleep / goal)
    }

    private var value: String {
        if todayAsleep > 0 { return Fmt.duration(todayAsleep) }
        return Fmt.goal(store.prefs.goalHours)
    }

    private var label: String {
        todayAsleep <= 0 && !store.sleeping ? "GOAL" : "ASLEEP"
    }

    // MARK: - Actions

    /// One tap on the offered rest. A rest that no longer fits — it overlaps a
    /// night, say — opens the editor on that day instead of doing nothing.
    private func addNap(_ offer: SleepSession) {
        switch store.acceptNapOffer() {
        case .saved?:
            Feedback.success(store.prefs.haptics)
        default:
            adding = NewSession(day: offer.day, kind: .nap)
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
