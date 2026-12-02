import SwiftUI

struct NowView: View {
    @EnvironmentObject private var store: Store
    @State private var showSettings = false
    @State private var editing: NightRef?
    @State private var creating = false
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
        .sheet(isPresented: $creating) {
            NightSheet(nightID: nil, day: store.now).environmentObject(store)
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
        timePill(
            symbol: "moon.fill",
            value: store.sleeping
                ? store.tracking.bedtime.map(Fmt.clock)
                : store.lastNight.map { Fmt.clock($0.bedtime) }
        )
        timePill(
            symbol: "sunrise.fill",
            value: store.sleeping ? nil : store.lastNight.map { Fmt.clock($0.wake) }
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

            if let last = store.lastNight, !store.sleeping {
                IconButton(symbol: "slider.horizontal.3", diameter: 56) {
                    editing = NightRef(id: last.id)
                }
            } else if !store.sleeping {
                IconButton(symbol: "plus", diameter: 56) {
                    creating = true
                }
            }
        }
    }

    private var strip: some View {
        let recent = Stats.window(store.nights, days: 14, now: store.now)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("LAST 14")
                    .font(.pickupMicro)
                    .tracking(1.6)
                    .foregroundStyle(Ink.faded)
                Spacer()
                Text(recent.isEmpty ? "—" : Fmt.compact(Stats.average(recent)))
                    .font(.pickupCaption)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
            }
            NightStrip(nights: recent, goal: store.prefs.goalHours)
                .frame(height: 84)
        }
        .padding(16)
        .card()
    }

    private var progress: Double {
        let goal = store.prefs.goalHours * 3600
        guard goal > 0 else { return 0 }
        if store.sleeping { return min(1, store.elapsed / goal) }
        guard let night = store.lastNight else { return 0 }
        return min(1, night.asleep / goal)
    }

    private var value: String {
        if store.sleeping { return Fmt.duration(store.elapsed) }
        if let night = store.lastNight { return Fmt.duration(night.asleep) }
        return Fmt.goal(store.prefs.goalHours)
    }

    private var label: String {
        store.lastNight == nil && !store.sleeping ? "GOAL" : "ASLEEP"
    }
}
