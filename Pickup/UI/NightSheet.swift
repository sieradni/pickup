import SwiftUI

/// One editor for both a session that was detected and one typed in by hand:
/// a night or a nap. Nothing reaches the store until Save, so a picker that is
/// still being dragged cannot write half a session or churn Health.
struct NightSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .largeTitle) private var durationSize: CGFloat = 38

    let nightID: UUID?
    let onDelete: ((SleepSession) -> Void)?

    @State private var draft: NightDraft
    @State private var loaded = false
    @State private var issue: DraftIssue?
    @State private var confirmingReplace = false

    init(
        nightID: UUID?,
        day: Date = Date(),
        kind: SessionKind = .night,
        now: Date = Date(),
        onDelete: ((SleepSession) -> Void)? = nil
    ) {
        self.nightID = nightID
        self.onDelete = onDelete
        _draft = State(
            initialValue: kind == .nap ? NightDraft.nap(for: day, now: now) : NightDraft.blank(for: day, now: now)
        )
    }

    private var validation: DraftIssue? { draft.validate(in: store.sessions) }

    private var notice: DraftIssue? {
        if let issue { return issue }
        if let validation, validation != .overlapsExisting { return validation }
        return nil
    }

    /// A window already covered is savable: Save asks before replacing it.
    private var canSave: Bool {
        guard let validation else { return true }
        return validation == .overlapsExisting
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Ink.bg.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        summary
                        form
                        notes
                        if let notice {
                            message(notice.message)
                        }
                        if nightID != nil {
                            deleteButton
                        }
                    }
                    .padding(20)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .font(.pickupLabel)
                        .foregroundStyle(Ink.dim)
                        .frame(minHeight: Layout.minTarget)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .font(.pickupBody)
                        .foregroundStyle(canSave ? Ink.accent : Ink.faded)
                        .disabled(!canSave)
                        .frame(minHeight: Layout.minTarget)
                }
            }
            .toolbarBackground(Ink.bg, for: .navigationBar)
        }
        .presentationDetents([.large])
        .presentationBackground(Ink.bg)
        .onAppear(perform: load)
        .onChange(of: draft) { _, _ in issue = nil }
        .confirmationDialog(
            "Another session covers that time. Replace it?",
            isPresented: $confirmingReplace,
            titleVisibility: .visible
        ) {
            Button("Replace", role: .destructive) { commit(replacing: true) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var title: String {
        if nightID != nil { return draft.kind.title }
        return draft.kind == .nap ? "New nap" : "New night"
    }

    // MARK: - Summary

    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Fmt.duration(draft.asleep))
                    .font(.system(size: durationSize, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                Text("ASLEEP")
                    .font(.pickupMicro)
                    .tracking(1.6)
                    .foregroundStyle(Ink.faded)
            }
            HStack(spacing: 6) {
                Image(systemName: draft.kind.symbol)
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.faded)
                Text(draft.day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.dim)
            }
            stageBar
            HStack(spacing: 0) {
                metric(Fmt.duration(draft.window), caption: "in bed")
                rule
                metric(Fmt.duration(draft.awake), caption: "awake")
                rule
                metric(efficiency, caption: "efficiency")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .card()
    }

    @ViewBuilder
    private var stageBar: some View {
        let segments = draft.stages.filter { $0.duration > 60 }
        GeometryReader { geo in
            if segments.isEmpty {
                ZStack(alignment: .leading) {
                    Capsule().fill(Ink.surface)
                    Capsule()
                        .fill(Glow.sleep)
                        .frame(width: max(2, geo.size.width * CGFloat(draft.efficiency)))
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

    private func metric(_ value: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.pickupValue)
                .monospacedDigit()
                .foregroundStyle(Ink.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption)
                .font(.pickupMicro)
                .foregroundStyle(Ink.faded)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var rule: some View {
        Rectangle()
            .fill(Ink.line)
            .frame(width: 1, height: 30)
            .padding(.horizontal, 12)
    }

    private var efficiency: String {
        guard draft.window > 0 else { return "—" }
        return "\(Int((draft.efficiency * 100).rounded()))%"
    }

    // MARK: - Form

    private var form: some View {
        VStack(spacing: 0) {
            kindRow
            divider
            dayRow
            divider
            timeRow(
                symbol: "moon.fill",
                title: "Bed",
                date: Binding(
                    get: { draft.bedtime },
                    set: { draft.setBed($0) }
                )
            )
            divider
            timeRow(
                symbol: "sunrise.fill",
                title: "Wake",
                date: Binding(
                    get: { draft.wake },
                    set: { draft.setWake($0) }
                )
            )
            divider
            shiftRows
            divider
            sleptRow
        }
        .padding(.horizontal, 16)
        .background(
            Ink.surface.opacity(0.45),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private var kindRow: some View {
        HStack(spacing: 12) {
            Image(systemName: draft.kind.symbol)
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
                .frame(width: 18)
            Text("Kind")
                .font(.pickupLabel)
                .foregroundStyle(Ink.text)
            Spacer()
            Picker(
                "Kind",
                selection: Binding(
                    get: { draft.kind },
                    set: { draft.setKind($0) }
                )
            ) {
                Text("Night").tag(SessionKind.night)
                Text("Nap").tag(SessionKind.nap)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 160)
            .tint(Ink.accent)
        }
        .padding(.vertical, 4)
        .frame(minHeight: Layout.rowHeight)
    }

    private var dayRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "calendar")
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
                .frame(width: 18)
            Text("Wake day")
                .font(.pickupLabel)
                .foregroundStyle(Ink.text)
            Spacer()
            DatePicker(
                "Wake day",
                selection: Binding(
                    get: { draft.day },
                    set: { draft.shiftDay(to: $0) }
                ),
                displayedComponents: .date
            )
            .labelsHidden()
            .datePickerStyle(.compact)
            .tint(Ink.dim)
            .frame(minHeight: Layout.minTarget)
        }
        .padding(.vertical, 4)
        .frame(minHeight: Layout.rowHeight)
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
            DatePicker("", selection: date, displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
                .datePickerStyle(.compact)
                .tint(Ink.dim)
                .frame(minHeight: Layout.minTarget)
        }
        .padding(.vertical, 4)
        .frame(minHeight: Layout.rowHeight)
    }

    private var shiftRows: some View {
        VStack(spacing: 4) {
            shiftRow(
                symbol: "moon.fill",
                title: "Move bed",
                back: { draft.moveBed(by: -15 * 60) },
                forward: { draft.moveBed(by: 15 * 60) }
            )
            shiftRow(
                symbol: "sunrise.fill",
                title: "Move wake",
                back: { draft.moveWake(by: -15 * 60) },
                forward: { draft.moveWake(by: 15 * 60) }
            )
        }
        .padding(.vertical, 6)
    }

    private func shiftRow(
        symbol: String,
        title: String,
        back: @escaping () -> Void,
        forward: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
                .frame(width: 18)
            Text(title)
                .font(.pickupLabel)
                .foregroundStyle(Ink.text)
            Spacer()
            chip("−15m", action: back)
            chip("+15m", action: forward)
        }
        .frame(minHeight: Layout.minTarget)
    }

    private var sleptRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "bed.double.fill")
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.dim)
                    .frame(width: 18)
                Text("Slept")
                    .font(.pickupLabel)
                    .foregroundStyle(Ink.text)
                Spacer()
                chip("−5m") { draft.setSlept(draft.asleep - 5 * 60) }
                Text(Fmt.duration(draft.asleep))
                    .font(.pickupBody)
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
                    .lineLimit(1)
                chip("+5m") { draft.setSlept(draft.asleep + 5 * 60) }
            }
            Slider(
                value: Binding(
                    get: { draft.asleep / 60 },
                    set: { draft.setSlept($0 * 60) }
                ),
                in: 0...max(60, draft.window / 60),
                step: 5
            )
            .tint(Ink.accent)
            Text("\(Fmt.duration(draft.awake)) awake inside the window")
                .font(.pickupCaption)
                .foregroundStyle(Ink.faded)
        }
        .padding(.vertical, 10)
        .frame(minHeight: Layout.rowHeight)
    }

    private func chip(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.pickupFootnote)
                .monospacedDigit()
                .foregroundStyle(Ink.dim)
                .frame(minWidth: Layout.minTarget, minHeight: Layout.minTarget)
                .background(Ink.surface.opacity(0.7), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var divider: some View {
        Rectangle().fill(Ink.line).frame(height: 1)
    }

    // MARK: - Notes

    private var notes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("NOTE")
                .font(.pickupMicro)
                .tracking(1.6)
                .foregroundStyle(Ink.faded)
            TextField(
                "Travel, illness, anything worth remembering",
                text: $draft.note,
                axis: .vertical
            )
            .font(.pickupLabel)
            .foregroundStyle(Ink.text)
            .lineLimit(2...6)
            .padding(14)
            .frame(minHeight: Layout.minTarget)
            .background(
                Ink.surface.opacity(0.45),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
    }

    // MARK: - Messages and delete

    private func message(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.pickupMicro)
            Text(text)
                .font(.pickupCaption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Ink.warning)
        .padding(14)
        .background(
            Ink.warning.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var deleteButton: some View {
        Button {
            guard let nightID else { return }
            if let removed = store.delete(nightID) { onDelete?(removed) }
            dismiss()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "trash")
                Text(draft.kind == .nap ? "Delete nap" : "Delete session")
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

    // MARK: - Actions

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let nightID else { return }
        guard let session = store.session(nightID) else {
            dismiss()
            return
        }
        draft = NightDraft(night: session)
    }

    private func save() {
        guard validation != .overlapsExisting else {
            confirmingReplace = true
            return
        }
        commit(replacing: false)
    }

    private func commit(replacing: Bool) {
        switch store.save(draft, replacingOverlap: replacing) {
        case .saved:
            dismiss()
        case .conflict:
            confirmingReplace = true
        case .invalid(let problem):
            issue = problem
        }
    }
}
