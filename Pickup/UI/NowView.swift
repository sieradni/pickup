import SwiftUI

struct NowView: View {
    @EnvironmentObject private var store: Store
    @State private var showSettings = false
    @State private var editing: NightRef?
    @State private var adding: SessionKind?
    @State private var pulse = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var displaySize: CGFloat = 52
    @ScaledMetric(relativeTo: .largeTitle) private var ringBase: CGFloat = 268

    var body: some View {
        ZStack {
            NightSky()
            ScrollView {
                VStack(spacing: 26) {
                    header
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
        }
        .sheet(isPresented: $showSettings) {
            SettingsView().environmentObject(store)
        }
        .sheet(item: $editing) { ref in
            NightSheet(nightID: ref.id).environmentObject(store)
        }
        .sheet(item: $adding) { kind in
            NightSheet(nightID: nil, day: store.now, kind: kind, now: store.now)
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
            IconButton(symbol: "gearshape.fill") {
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
        if store.sleeping, let bedtime = store.tracking.bedtime {
            return Fmt.clock(bedtime)
        }
        return Date.now.formatted(.dateTime.month(.abbreviated).day())
    }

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

    @ViewBuilder
    private var pills: some View {
        let entries = todaySessions
        timePill(
            symbol: "moon.fill",
            value: store.sleeping ? store.tracking.bedtime.map(Fmt.clock) : entries.first.map { Fmt.clock($0.bedtime) }
        )
        timePill(
            symbol: "sunrise.fill",
            value: store.sleeping ? nil : entries.last.map { Fmt.clock($0.wake) }
        )
    }

    private func timePill(symbol: String, value: String?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.pickupMicro)
                .foregroundStyle(Ink.faded)
            Text(value ?? "—")
                .font(.pickupLabel)
                .monospacedDigit()
                .foregroundStyle(value == nil ? Ink.faded : Ink.text)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: Layout.minTarget)
        .background(Ink.surface.opacity(0.4), in: Capsule())
        .overlay(Capsule().stroke(Ink.line, lineWidth: 1))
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
                IconButton(symbol: SessionKind.nap.symbol, diameter: 56) {
                    adding = .nap
                }
            }

            if let last = store.lastSession, !store.sleeping {
                IconButton(symbol: "slider.horizontal.3", diameter: 56) {
                    editing = NightRef(id: last.id)
                }
            } else if !store.sleeping {
                IconButton(symbol: "plus", diameter: 56) {
                    adding = .night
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
                Text("Nothing yet. Sleep, a nap, or a session you remember can be added here.")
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
                Image(systemName: session.kind.symbol)
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.faded)
                    .frame(width: 18)
                Text(Fmt.span(session.bedtime, session.wake))
                    .font(.pickupFootnote)
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
                if session.kind == .nap {
                    Text("nap")
                        .font(.pickupMicro)
                        .foregroundStyle(Ink.faded)
                }
                Spacer(minLength: 6)
                Text(Fmt.duration(session.asleep))
                    .font(.pickupFootnote)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
                Image(systemName: session.source.symbol)
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.faded)
            }
            .frame(minHeight: Layout.minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
        }
        .padding(16)
        .card()
    }

    private var todaySessions: [SleepSession] {
        store.sessionsOn(store.now)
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
}
