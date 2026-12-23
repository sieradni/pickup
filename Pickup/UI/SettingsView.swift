import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth: CGFloat = 24

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let issue = store.storageIssue {
                        StorageNotice(text: issue.message)
                    }
                    goal
                    detection
#if HEALTHKIT
                    healthSection
#endif
                    general
                    footer
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)
            .background(Ink.bg)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .font(.pickupBody)
                        .foregroundStyle(Ink.accent)
                        .frame(minWidth: Layout.minTarget, minHeight: Layout.minTarget)
                }
            }
            .toolbarBackground(Ink.bg, for: .navigationBar)
        }
        .presentationDetents([.large])
        .presentationBackground(Ink.bg)
    }

    private var goal: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sleep goal")
                    .font(.pickupLabel)
                    .foregroundStyle(Ink.text)
                Spacer()
                Text(Fmt.goal(store.prefs.goalHours))
                    .font(.pickupValue)
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
            }
            .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { store.prefs.goalHours },
                    set: { store.setGoal($0) }
                ),
                in: 4...10,
                step: 0.25
            )
            .tint(Ink.accent)
            .frame(minHeight: Layout.minTarget)
            .accessibilityLabel("Sleep goal")
            .accessibilityValue(Fmt.goal(store.prefs.goalHours))
        }
        .padding(16)
        .card()
    }

    // MARK: - Finding sleep

    private var detection: some View {
        section("Finding sleep") {
            toggleRow(
                symbol: "wand.and.stars",
                title: "Find sleep automatically",
                detail: "Reads when this phone lay still and when it was picked up.",
                isOn: Binding(
                    get: { store.detection == .on },
                    set: { value in Task { await store.setMotionRead(value) } }
                )
            )
            .disabled(store.detection == .unavailable || store.detection == .denied)
            if store.detection == .denied {
                notice("Motion access is off for Pickup.", canOpenSettings: true)
            } else if store.detection == .unavailable {
                notice("This device keeps no motion history, so times are read from when you open the app.")
            }
            divider
            toggleRow(
                symbol: "sun.horizon.fill",
                title: "Ask about daytime rests",
                detail: "When this phone lies still for a while by day, Now asks if you slept.",
                isOn: Binding(
                    get: { store.prefs.napDetection },
                    set: { value in Task { await store.setNapDetection(value) } }
                )
            )
            .disabled(store.detection != .on)
            divider
            toggleRow(
                symbol: "bell.fill",
                title: "Morning summary",
                detail: "A quiet notification with last night's sleep.",
                isOn: Binding(
                    get: { store.prefs.morningSummary },
                    set: { value in Task { await store.setMorningSummary(value) } }
                )
            )
            if store.prefs.morningSummary, UIApplication.shared.backgroundRefreshStatus != .available {
                notice("Background App Refresh is off, so the summary cannot be sent.", canOpenSettings: true)
            }
        }
    }

#if HEALTHKIT
    private var healthSection: some View {
        section("Apple Health") {
            toggleRow(
                symbol: "heart.fill",
                title: "Read sleep",
                detail: "Uses sleep from a watch or another app when Health has it.",
                isOn: Binding(
                    get: { store.prefs.healthRead },
                    set: { value in Task { await store.setHealthRead(value) } }
                )
            )
            divider
            toggleRow(
                symbol: "square.and.arrow.down",
                title: "Save sleep",
                detail: "Writes your nights and naps to Health.",
                isOn: Binding(
                    get: { store.prefs.healthWrite },
                    set: { value in Task { await store.setHealthWrite(value) } }
                )
            )
            if store.health == .denied {
                notice("Health access is off for Pickup.", canOpenSettings: true)
            } else if store.health == .unavailable {
                notice("Health is not available on this device.")
            }
        }
    }
#endif

    private var general: some View {
        section("General") {
            toggleRow(
                symbol: "hand.tap.fill",
                title: "Haptics",
                detail: nil,
                isOn: Binding(
                    get: { store.prefs.haptics },
                    set: { store.setHaptics($0) }
                )
            )
        }
    }

    private var footer: some View {
        Text("Your sleep stays on this phone. Nothing is uploaded.\nPickup \(version)")
            .font(.pickupFootnote)
            .foregroundStyle(Ink.faded)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Pieces

    private func section<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title)
            VStack(spacing: 0) {
                content()
            }
            .card()
        }
    }

    private var divider: some View {
        Rectangle().fill(Ink.line).frame(height: 1)
    }

    private func toggleRow(
        symbol: String,
        title: String,
        detail: String?,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: symbol)
                        .font(.pickupFootnote)
                        .foregroundStyle(Ink.accent)
                        .frame(width: iconWidth)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.pickupLabel)
                        .foregroundStyle(Ink.text)
                    if let detail {
                        Text(detail)
                            .font(.pickupCaption)
                            .foregroundStyle(Ink.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .tint(Ink.accent)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: Layout.rowHeight)
    }

    private func notice(_ text: String, canOpenSettings: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(text)
                .font(.pickupFootnote)
                .foregroundStyle(Ink.warning)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if canOpenSettings {
                Button("Settings") { PhoneSettings.open() }
                    .font(.pickupLabel)
                    .foregroundStyle(Ink.accent)
                    .frame(minHeight: Layout.minTarget)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }
}
