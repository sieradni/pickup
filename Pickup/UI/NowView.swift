import SwiftUI

struct NowView: View {
    @EnvironmentObject private var store: Store
    @State private var showSettings = false
    @State private var editing: NightRef?
    @State private var pulse = false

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
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Date.now.formatted(.dateTime.weekday(.wide)))
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(Ink.text)
                HStack(spacing: 6) {
                    if store.sleeping {
                        Circle()
                            .fill(Color(hex: 0x5FE3B0))
                            .frame(width: 6, height: 6)
                            .opacity(pulse ? 0.25 : 1)
                    }
                    Text(subtitle)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(Ink.dim)
                }
            }
            Spacer()
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Ink.dim)
                    .frame(width: 40, height: 40)
                    .background(Ink.surface.opacity(0.55), in: Circle())
                    .overlay(Circle().stroke(Ink.line, lineWidth: 1))
            }
            .buttonStyle(.plain)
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
            .frame(width: 268, height: 268)

            VStack(spacing: 10) {
                Text(value)
                    .font(.system(size: 52, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .contentTransition(.numericText())
                Text(label)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(2.2)
                    .foregroundStyle(Ink.faded)
            }
            .padding(.horizontal, 40)
        }
        .padding(.top, 6)
    }

    private var times: some View {
        HStack(spacing: 10) {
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
    }

    private func timePill(symbol: String, value: String?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Ink.faded)
            Text(value ?? "—")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(value == nil ? Ink.faded : Ink.text)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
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
                        .font(.system(size: 16, weight: .semibold))
                    Text(store.sleeping ? "Wake" : "Sleep")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                }
                .foregroundStyle(store.sleeping ? Color(hex: 0x231404) : Color.white)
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
                Button {
                    editing = NightRef(id: last.id)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Ink.dim)
                        .frame(width: 56, height: 56)
                        .background(Ink.surface.opacity(0.55), in: Circle())
                        .overlay(Circle().stroke(Ink.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var strip: some View {
        let recent = Stats.window(store.nights, days: 14, now: store.now)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("LAST 14")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(1.6)
                    .foregroundStyle(Ink.faded)
                Spacer()
                Text(recent.isEmpty ? "—" : Fmt.compact(Stats.average(recent)))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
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
