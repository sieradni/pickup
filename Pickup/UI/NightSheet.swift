import SwiftUI

/// One editor for both a session that was detected and one typed in by hand:
/// a night or a nap. Nothing reaches the store until Save, so a picker that is
/// still being dragged cannot write half a session or churn Health.
///
/// A new session opens on the app's own guess rather than a fixed 23:00, and
/// says where that guess came from. The times are adjusted where they are
/// shown: one tap on a time, and a nudge either way beside it.
struct NightSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .largeTitle) private var durationSize: CGFloat = 38

    let nightID: UUID?

    @State private var draft: NightDraft
    @State private var loaded = false
    @State private var issue: DraftIssue?
    @State private var confirming: Confirm?
    @State private var suggestion: SleepSuggestion?
    @State private var options: [SleepSuggestion] = []
    @State private var original: SleepSession?

    /// The two things the sheet can do that need a second tap.
    private enum Confirm: String, Identifiable, Equatable {
        case replace
        case delete

        var id: String { rawValue }
    }

    init(
        nightID: UUID?,
        day: Date = Date(),
        kind: SessionKind = .night,
        now: Date = Date()
    ) {
        self.nightID = nightID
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

    /// The draft has moved away from the window the app proposed.
    private var drifted: Bool {
        guard let suggestion else { return false }
        return !draft.matches(suggestion)
    }

    /// A detected session nobody has looked at yet.
    private var detected: SleepSession? {
        guard let original, original.source != .manual, !original.reviewed else { return nil }
        return original
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Ink.bg.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        summary
                        if let notice {
                            message(notice.message, warning: true)
                        }
                        if validation == .overlapsExisting {
                            message(replaceMessage, warning: false)
                        }
                        if let detected {
                            detectedBanner(detected)
                        }
                        if !options.isEmpty, nightID == nil {
                            suggestionsStrip
                        }
                        form
                        notes
                        if detected != nil {
                            looksRight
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
        .onChange(of: draft.kind) { _, next in
            guard nightID == nil, loaded else { return }
            reseed(kind: next)
        }
        .confirmationDialog(
            confirmTitle,
            isPresented: Binding(
                get: { confirming != nil },
                set: { if !$0 { confirming = nil } }
            ),
            titleVisibility: .visible,
            presenting: confirming
        ) { choice in
            switch choice {
            case .replace:
                Button("Replace", role: .destructive) { commit(replacing: true) }
            case .delete:
                Button("Delete", role: .destructive) { deleteNow() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text(choice == .delete ? deleteMessage : replaceMessage)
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
            if let suggestion, nightID == nil {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("SUGGESTED")
                        .font(.pickupMicro)
                        .tracking(1.4)
                        .foregroundStyle(Ink.accent)
                    Text(suggestion.reason)
                        .font(.pickupCaption)
                        .foregroundStyle(Ink.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if drifted {
                        Button("Reset") { draft.apply(suggestion) }
                            .font(.pickupCaption)
                            .foregroundStyle(Ink.accent)
                            .frame(minHeight: Layout.minTarget)
                    }
                }
            }
            stageBar
            if !stageShares.isEmpty {
                StageLegend(shares: stageShares)
            }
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

    private var stageShares: [StageShare] {
        StageSplit.shares(draft.stages)
    }

    @ViewBuilder
    private var stageBar: some View {
        let segments = draft.stages.filter { $0.duration > 60 }
        // A detected night carries only the awake stretches the phone saw, so a
        // stage layout would draw them as the whole night. It falls back to the
        // efficiency bar until there is a real sleep stage to draw beside them.
        let measured = segments.contains { $0.kind != .awake }
        GeometryReader { geo in
            if !measured {
                ZStack(alignment: .leading) {
                    Capsule().fill(Ink.surface)
                    Capsule()
                        .fill(Glow.sleep)
                        .frame(width: max(2, geo.size.width * CGFloat(draft.efficiency)))
                }
            } else {
                let total = max(1, segments.reduce(0) { $0 + $1.duration })
                let gap = CGFloat(max(0, segments.count - 1)) * 1.5
                let room = max(1, geo.size.width - gap)
                HStack(spacing: 1.5) {
                    ForEach(segments.indices, id: \.self) { index in
                        Rectangle()
                            .fill(StageInk.color(segments[index].kind))
                            .frame(width: max(1.5, room * CGFloat(segments[index].duration / total)))
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            stageShares.isEmpty
                ? "Efficiency \(efficiency)"
                : stageShares.map { "\(StageSplit.name($0.kind)) \(StageSplit.percent($0.share))" }.joined(separator: ", ")
        )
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

    // MARK: - Guesses

    /// The windows the app would offer, so a guess can be swapped for another
    /// without typing anything.
    private var suggestionsStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("START FROM")
                .font(.pickupMicro)
                .tracking(1.6)
                .foregroundStyle(Ink.faded)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(options) { option in
                        suggestionChip(option)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func suggestionChip(_ option: SleepSuggestion) -> some View {
        let selected = draft.matches(option)
        return Button {
            draft.apply(option)
            Feedback.tap(store.prefs.haptics)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(option.label)
                    .font(.pickupFootnote)
                    .foregroundStyle(selected ? Ink.text : Ink.dim)
                Text(Fmt.span(option.bedtime, option.wake))
                    .font(.pickupMicro)
                    .monospacedDigit()
                    .foregroundStyle(Ink.faded)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: Layout.minTarget)
            .background(
                Ink.surface.opacity(selected ? 0.8 : 0.45),
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(selected ? Ink.accent : Ink.line, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func detectedBanner(_ session: SleepSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: session.source.symbol)
                    .font(.pickupMicro)
                Text(session.source == .health ? "Imported from Apple Health" : "Detected from your phone")
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.text)
                Spacer(minLength: 0)
            }
            Text("\(Fmt.span(session.bedtime, session.wake)) was added without you typing it. Nudge the times, or say it looks right.")
                .font(.pickupCaption)
                .foregroundStyle(Ink.dim)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                draft.apply(session)
            } label: {
                Text("Use detected times")
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.accent)
                    .padding(.horizontal, 14)
                    .frame(minHeight: Layout.minTarget)
                    .background(Ink.surface.opacity(0.6), in: Capsule())
                    .overlay(Capsule().stroke(Ink.line, lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(
            Ink.accent.opacity(0.1),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .foregroundStyle(Ink.accent)
    }

    /// Accepts the app's recording as it stands, without changing a value.
    private var looksRight: some View {
        Button {
            if let nightID { store.markReviewed(nightID) }
            dismiss()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                Text("Looks right")
            }
            .font(.pickupHeadline)
            .foregroundStyle(Ink.text)
            .frame(maxWidth: .infinity)
            .frame(minHeight: Layout.rowHeight)
            .background(Ink.surface.opacity(0.6), in: Capsule())
            .overlay(Capsule().stroke(Ink.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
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
                ),
                nudge: { draft.moveBed(by: $0) }
            )
            divider
            timeRow(
                symbol: "sunrise.fill",
                title: "Wake",
                date: Binding(
                    get: { draft.wake },
                    set: { draft.setWake($0) }
                ),
                nudge: { draft.moveWake(by: $0) }
            )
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

    /// The time on its own line, a one-tap time picker, and the two nudges that
    /// fix a guess nine times out of ten.
    private func timeRow(
        symbol: String,
        title: String,
        date: Binding<Date>,
        nudge: @escaping (TimeInterval) -> Void
    ) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.pickupCaption)
                    .foregroundStyle(Ink.dim)
                    .frame(width: 18)
                Text(title)
                    .font(.pickupLabel)
                    .foregroundStyle(Ink.text)
                Spacer(minLength: 6)
                DatePicker("", selection: date, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .tint(Ink.dim)
                    .frame(minHeight: Layout.minTarget)
            }
            HStack(spacing: 8) {
                Text(date.wrappedValue.formatted(.dateTime.weekday(.abbreviated).day()))
                    .font(.pickupMicro)
                    .foregroundStyle(Ink.faded)
                Spacer(minLength: 0)
                chip("−15m") { nudge(-15 * 60) }
                chip("+15m") { nudge(15 * 60) }
            }
        }
        .padding(.vertical, 6)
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

    private func message(_ text: String, warning: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "arrow.triangle.2.circlepath")
                .font(.pickupMicro)
            Text(text)
                .font(.pickupCaption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(warning ? Ink.warning : Ink.dim)
        .padding(14)
        .background(
            (warning ? Ink.warning : Ink.surface).opacity(0.08),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var deleteButton: some View {
        Button {
            confirming = .delete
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
        guard let nightID else {
            reseed(kind: draft.kind)
            return
        }
        guard let session = store.session(nightID) else {
            dismiss()
            return
        }
        original = session
        draft = NightDraft(night: session)
    }

    /// Replaces the draft with the app's guess for the day it is filed under.
    /// With no guess — a day that is already taken, or one before there was
    /// anything to learn from — the plain default for the kind fills in, so the
    /// window never keeps the length of the kind that was just switched away.
    private func reseed(kind: SessionKind) {
        options = store.suggestions(kind: kind, day: draft.day)
        if let best = options.first {
            suggestion = best
            draft.apply(best)
            return
        }
        suggestion = nil
        var fallback = kind == .nap
            ? NightDraft.nap(for: draft.day)
            : NightDraft.blank(for: draft.day)
        fallback.note = draft.note
        draft = fallback
    }

    /// The stored sessions the window on screen would cover. A replacement can
    /// remove more than one, so the question says how many.
    private var overlapped: [SleepSession] {
        let record = SleepSession(
            id: draft.id ?? UUID(),
            bedtime: draft.bedtime,
            wake: draft.wake,
            source: .manual,
            kind: draft.kind
        )
        return SessionRules.covering(record, in: store.sessions)
    }

    private var replaceMessage: String {
        let count = overlapped.count
        if count <= 1 {
            return "Saving removes the session that already covers this time. You can undo for a few seconds."
        }
        return "Saving removes \(count) sessions that already cover this time. You can undo for a few seconds."
    }

    private var deleteMessage: String {
        "The session is removed from this phone. You can undo for a few seconds."
    }

    private var confirmTitle: String {
        if confirming == Confirm.delete {
            return "Delete this \(draft.kind.title.lowercased())?"
        }
        return "Replace what is already there?"
    }

    private func save() {
        guard validation != .overlapsExisting else {
            confirming = .replace
            return
        }
        commit(replacing: false)
    }

    private func commit(replacing: Bool) {
        switch store.save(draft, replacingOverlap: replacing) {
        case .saved:
            dismiss()
        case .conflict:
            confirming = .replace
        case .invalid(let problem):
            issue = problem
        }
    }

    private func deleteNow() {
        guard let nightID else { return }
        store.delete(nightID)
        dismiss()
    }
}
