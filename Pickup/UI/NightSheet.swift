import SwiftUI

struct NightSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var durationSize: CGFloat = 38
    let nightID: UUID

    var body: some View {
        NavigationStack {
            ZStack {
                Ink.bg.ignoresSafeArea()
                if let night = store.night(nightID) {
                    content(night)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.pickupCaption)
                            .foregroundStyle(Ink.dim)
                            .frame(width: Layout.minTarget, height: Layout.minTarget)
                            .contentShape(Rectangle())
                    }
                }
            }
            .toolbarBackground(Ink.bg, for: .navigationBar)
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(430), .large])
        .presentationBackground(Ink.bg)
        .presentationDragIndicator(.hidden)
    }

    private func content(_ night: SleepNight) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Fmt.duration(night.asleep))
                            .font(.system(size: durationSize, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Ink.text)
                            .lineLimit(1)
                            .minimumScaleFactor(0.4)
                        Text(night.day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                            .font(.pickupCaption)
                            .foregroundStyle(Ink.dim)
                    }
                    Spacer()
                    Image(systemName: night.source.symbol)
                        .font(.pickupCaption)
                        .foregroundStyle(Ink.faded)
                        .frame(width: Layout.minTarget, height: Layout.minTarget)
                        .background(Ink.surface, in: Circle())
                }

                stageBar(night)

                VStack(spacing: 0) {
                    timeRow(
                        symbol: "moon.fill",
                        title: "Bed",
                        date: Binding(
                            get: { night.bedtime },
                            set: { store.setBedtime(nightID, to: $0) }
                        )
                    )
                    Rectangle().fill(Ink.line).frame(height: 1)
                    timeRow(
                        symbol: "sunrise.fill",
                        title: "Wake",
                        date: Binding(
                            get: { night.wake },
                            set: { store.setWake(nightID, to: $0) }
                        )
                    )
                }
                .padding(.horizontal, 16)
                .background(
                    Ink.surface.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )

                Button {
                    store.delete(night.id)
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "trash")
                        Text("Delete")
                    }
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.danger)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: Layout.rowHeight)
                    .background(
                        Ink.danger.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(20)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func stageBar(_ night: SleepNight) -> some View {
        let segments = night.stages.filter { $0.duration > 60 }
        GeometryReader { geo in
            if segments.isEmpty {
                ZStack(alignment: .leading) {
                    Capsule().fill(Ink.surface)
                    Capsule()
                        .fill(Glow.sleep)
                        .frame(width: geo.size.width * CGFloat(night.efficiency))
                }
            } else {
                let total = max(1, segments.reduce(0) { $0 + $1.duration })
                HStack(spacing: 1.5) {
                    ForEach(segments.indices, id: \.self) { index in
                        Rectangle()
                            .fill(StageInk.color(segments[index].kind))
                            .frame(width: max(1.5, geo.size.width * CGFloat(segments[index].duration / total)))
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: 10)
    }

    private func timeRow(symbol: String, title: String, date: Binding<Date>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
                .frame(width: 18)
            Text(title)
                .font(.pickupLabel)
                .foregroundStyle(Ink.text)
            Spacer()
            DatePicker("", selection: date, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.compact)
                .tint(Ink.dim)
                .frame(minHeight: Layout.minTarget)
        }
        .padding(.vertical, 4)
        .frame(minHeight: Layout.rowHeight)
    }
}
