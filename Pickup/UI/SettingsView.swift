import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            ZStack {
                Ink.bg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 12) {
                        goal
                        sensorsCard
                        miscCard
                    }
                    .padding(20)
                }
                .scrollIndicators(.hidden)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("Settings")
                        .font(.pickupHeadline)
                        .foregroundStyle(Ink.text)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.pickupCaption)
                            .foregroundStyle(Ink.dim)
                    }
                }
            }
            .toolbarBackground(Ink.bg, for: .navigationBar)
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(500), .large])
        .presentationBackground(Ink.bg)
    }

    private var goal: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "target")
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
                    .frame(width: 22)
                Text("Goal")
                    .font(.pickupLabel)
                    .foregroundStyle(Ink.text)
                Spacer()
                Text(Fmt.goal(store.prefs.goalHours))
                    .font(.pickupBody)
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

    /// What the sensors section promises, which differs by build.
    private var privacyLine: String {
#if HEALTHKIT
        "Motion and Health are read on this phone and stay on it. Nothing is uploaded."
#else
        "Motion is read on this phone and stays on it. Nothing is uploaded."
#endif
    }

    /// Health rows only exist in the build that carries the capability.
    private var sensorsCard: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock.fill")
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
                    .frame(width: 22)
                Text(privacyLine)
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.faded)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            divider
#if HEALTHKIT
            toggleRow(
                symbol: "heart.fill",
                title: "Health",
                isOn: Binding(
                    get: { store.prefs.healthRead },
                    set: { value in Task { await store.setHealthRead(value) } }
                )
            )
            divider
            toggleRow(
                symbol: "square.and.arrow.down",
                title: "Save sessions",
                isOn: Binding(
                    get: { store.prefs.healthWrite },
                    set: { value in Task { await store.setHealthWrite(value) } }
                )
            )
            divider
#endif
            toggleRow(
                symbol: "figure.walk.motion",
                title: "Motion",
                isOn: Binding(
                    get: { store.prefs.motionRead },
                    set: { value in Task { await store.setMotionRead(value) } }
                )
            )
            divider
            toggleRow(
                symbol: "sun.horizon.fill",
                title: "Offer naps",
                isOn: Binding(
                    get: { store.prefs.napDetection },
                    set: { value in Task { await store.setNapDetection(value) } }
                )
            )
#if HEALTHKIT
            if store.health == .denied || store.health == .unavailable {
                divider
                warning(
                    store.health == .denied ? "Health access is off." : "Health is not available on this device.",
                    canOpenSettings: store.health == .denied
                )
            }
#endif
            if store.motion == .denied || store.motion == .unavailable {
                divider
                warning(
                    store.motion == .denied ? "Motion access is off." : "Motion is not available on this device.",
                    canOpenSettings: store.motion == .denied
                )
            }
        }
        .card(radius: 20)
    }

    private var divider: some View {
        Rectangle().fill(Ink.line).frame(height: 1)
    }

    private var miscCard: some View {
        VStack(spacing: 0) {
            if let issue = store.storageIssue {
                warning(issue.message)
                divider
            }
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
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
                    .frame(width: 22)
                Text("Pickup")
                    .font(.pickupLabel)
                    .foregroundStyle(Ink.text)
                Spacer()
                Text(version)
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.faded)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: Layout.rowHeight)
        }
        .card(radius: 20)
    }

    private func warning(_ text: String, canOpenSettings: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.pickupMicro)
            Text(text)
                .font(.pickupCaption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if canOpenSettings {
                Button("Settings") { openSettings() }
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.accent)
                    .frame(minHeight: Layout.minTarget)
            }
        }
        .foregroundStyle(Ink.warning)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func toggleRow(symbol: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.pickupFootnote)
                .foregroundStyle(Ink.dim)
                .frame(width: 22)
            Text(title)
                .font(.pickupLabel)
                .foregroundStyle(Ink.text)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(Ink.accent)
                .frame(minHeight: Layout.minTarget)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .frame(minHeight: Layout.rowHeight)
    }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }
}
