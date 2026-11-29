import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Ink.bg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        goal
                        healthCard
                        miscCard
                    }
                    .padding(20)
                }
                .scrollIndicators(.hidden)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("Settings")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(Ink.text)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Ink.dim)
                    }
                }
            }
            .toolbarBackground(Ink.bg, for: .navigationBar)
        }
        .presentationDetents([.height(500), .large])
        .presentationBackground(Ink.bg)
    }

    private var goal: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "target")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Ink.dim)
                    .frame(width: 22)
                Text("Goal")
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(Ink.text)
                Spacer()
                Text(Fmt.goal(store.prefs.goalHours))
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
                    .contentTransition(.numericText())
            }
            Slider(
                value: Binding(
                    get: { store.prefs.goalHours },
                    set: { store.setGoal($0) }
                ),
                in: 4...10,
                step: 0.25
            )
            .tint(Ink.accent)
        }
        .padding(16)
        .card(radius: 20)
    }

    private var healthCard: some View {
        VStack(spacing: 0) {
            toggleRow(
                symbol: "heart.fill",
                title: "Health",
                isOn: Binding(
                    get: { store.prefs.healthRead },
                    set: { value in Task { await store.setHealthRead(value) } }
                )
            )
            Rectangle().fill(Ink.line).frame(height: 1)
            toggleRow(
                symbol: "square.and.arrow.down",
                title: "Save nights",
                isOn: Binding(
                    get: { store.prefs.healthWrite },
                    set: { value in Task { await store.setHealthWrite(value) } }
                )
            )
            Rectangle().fill(Ink.line).frame(height: 1)
            toggleRow(
                symbol: "figure.walk.motion",
                title: "Motion",
                isOn: Binding(
                    get: { store.prefs.motionRead },
                    set: { value in Task { await store.setMotionRead(value) } }
                )
            )
            if store.health == .denied || store.health == .unavailable {
                Rectangle().fill(Ink.line).frame(height: 1)
                warning(store.health == .denied ? "Denied" : "Unavailable")
            }
            if store.motion == .denied || store.motion == .unavailable {
                Rectangle().fill(Ink.line).frame(height: 1)
                warning(store.motion == .denied ? "Denied" : "Unavailable")
            }
        }
        .card(radius: 20)
    }

    private var miscCard: some View {
        VStack(spacing: 0) {
            toggleRow(
                symbol: "iphone.radiowaves.left.and.right",
                title: "Haptics",
                isOn: Binding(
                    get: { store.prefs.haptics },
                    set: { store.setHaptics($0) }
                )
            )
            Rectangle().fill(Ink.line).frame(height: 1)
            HStack(spacing: 12) {
                Image(systemName: "moon.stars.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Ink.dim)
                    .frame(width: 22)
                Text("Pickup")
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(Ink.text)
                Spacer()
                Text(version)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Ink.faded)
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
        }
        .card(radius: 20)
    }

    private func warning(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
            Text(text)
                .font(.system(size: 12, weight: .medium, design: .rounded))
            Spacer()
        }
        .foregroundStyle(Color(hex: 0xFFB07A))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func toggleRow(symbol: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Ink.dim)
                .frame(width: 22)
            Text(title)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(Ink.text)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(Ink.accent)
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }
}
