import SwiftUI

/// One editor for both a session that was detected and one typed in by hand:
/// a night or a nap. Nothing reaches the store until Save, so a picker that is
/// still being dragged cannot write half a session or churn Health.
///
/// A new session opens on the app's own guess rather than a fixed 23:00, and
/// says where that guess came from. The times are clock times: which side of
/// midnight they fall on, and whether the result is a night or a nap, follows
/// from them.
struct NightSheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .largeTitle) private var durationSize: CGFloat = 38

    let nightID: UUID?

    @State private var draft: NightDraft
    @State private var loaded = false
    @State private var issue: DraftIssue?
    @State private var confirming: Confirm?
    @State private var options: [SleepSuggestion] = []
    @State private var original: SleepSession?
    /// The draft as it opened, so Save can tell a correction from a look.
    @State private var opened: NightDraft?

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
        guard let validation, !unchanged else { return true }
        return validation == .overlapsExisting
    }

    /// A detected session nobody has looked at yet.
    private var detected: SleepSession? {
        guard let original, original.source != .manual, !original.reviewed else { return nil }
        return original
    }

    private var unchanged: Bool { draft == opened }

    private var saveTitle: String {
        detected != nil && unchanged ? "Looks right" : "Save"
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
                        if validation == .overlapsExisting, !unchanged {
                            message(replaceMessage, warning: false)
                        }
                        if !options.isEmpty, nightID == nil {
                            suggestionsStrip
                        }
                        form
                        notes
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
                    Button(saveTitle, action: save)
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
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Fmt.duration(draft.asleep)) asleep")
                    .font(.system(size: durationSize, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Ink.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                Text(summaryLine)
                    .font(.pickupLabel)
                    .foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if !stageShares.isEmpty {
                stageBar
                StageLegend(shares: stageShares)
            }
            if let original, original.source != .manual {
                Text(Provenance.explain(original))
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summaryLine: String {
        let day = draft.day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        return draft.awake >= 60 ? "\(day), \(Fmt.duration(draft.window)) in bed" : day
    }

    private var stageShares: [StageShare] {
        StageSplit.shares(draft.stages)
    }

    /// The stages in the order they were slept.
    private var stageBar: some View {
        let segments = draft.stages.filter { $0.duration > 60 }
        return GeometryReader { geo in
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
        .frame(height: 10)
        .accessibilityHidden(true)
    }

    // MARK: - Guesses

    /// The windows the app would offer, so a guess can be swapped for another
    /// without typing anything.
    private var suggestionsStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Start from")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(options) { option in
                        suggestionChip(option)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            if let chosen = options.first(where: { draft.matches($0) }) {
                Text(chosen.reason)
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
                    .font(.pickupCaption)
                    .monospacedDigit()
                    .foregroundStyle(Ink.dim)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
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
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Form

    private var form: some View {
        VStack(spacing: 0) {
            if nightID == nil {
                kindRow
                divider
            }
            dayRow
            divider
            timeRow(
                symbol: "moon.fill",
                title: "Went to bed",
                date: Binding(
                    get: { draft.bedtime },
                    set: { draft.setBedClock($0) }
                ),
                nudge: { draft.moveBed(by: $0) }
            )
            divider
            timeRow(
                symbol: "sunrise.fill",
                title: "Woke up",
                date: Binding(
                    get: { draft.wake },
                    set: { draft.setWakeClock($0) }
                ),
                nudge: { draft.moveWake(by: $0) }
            )
            divider
            awakeRow
        }
        .padding(.horizontal, 16)
        .card()
    }

    private func rowTitle(_ title: String, symbol: String, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .font(.pickupFootnote)
                .foregroundStyle(Ink.accent)
                .frame(minWidth: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.pickupLabel)
                    .foregroundStyle(Ink.text)
                if let detail {
                    Text(detail)
                        .font(.pickupFootnote)
                        .monospacedDigit()
                        .foregroundStyle(Ink.dim)
                }
            }
        }
    }

    /// Only a new session asks: it changes which guess the editor starts from.
    /// After that the times decide, here as everywhere else.
    private var kindRow: some View {
        Picker(
            "Kind",
            selection: Binding(
                get: { draft.kind },
                set: { reseed(kind: $0) }
            )
        ) {
            Text("Night").tag(SessionKind.night)
            Text("Nap").tag(SessionKind.nap)
        }
        .pickerStyle(.segmented)
        .frame(minHeight: Layout.rowHeight)
    }

    private var dayRow: some View {
        AdaptiveRow {
            rowTitle("Woke up on", symbol: "calendar")
        } control: {
            DatePicker(
                "Woke up on",
                selection: Binding(
                    get: { draft.day },
                    set: { day in
                        draft.shiftDay(to: day)
                        if nightID == nil {
                            options = store.suggestions(kind: draft.kind, day: draft.day)
                        }
                    }
                ),
                in: ...Date(),
                displayedComponents: .date
            )
            .labelsHidden()
            .datePickerStyle(.compact)
            .frame(minHeight: Layout.minTarget)
        }
        .padding(.vertical, 4)
        .frame(minHeight: Layout.rowHeight)
    }

    /// A one-tap time picker, and under it the day the time falls on with the
    /// two nudges that fix a guess nine times out of ten.
    private func timeRow(
        symbol: String,
        title: String,
        date: Binding<Date>,
        nudge: @escaping (TimeInterval) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            AdaptiveRow {
                rowTitle(title, symbol: symbol)
            } control: {
                DatePicker(title, selection: date, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .frame(minHeight: Layout.minTarget)
            }
            AdaptiveRow {
                Text(date.wrappedValue.formatted(.dateTime.weekday(.wide).day()))
                    .font(.pickupFootnote)
                    .foregroundStyle(Ink.dim)
            } control: {
                HStack(spacing: 8) {
                    chip("−15m", spoken: "\(title) 15 minutes earlier") {
                        nudge(-15 * 60)
                        draft.fitKind()
                    }
                    chip("+15m", spoken: "\(title) 15 minutes later") {
                        nudge(15 * 60)
                        draft.fitKind()
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var awakeText: String {
        draft.awake < 60 ? "None" : Fmt.duration(draft.awake)
    }

    /// Time awake inside the window. Counting up from none keeps a night with
    /// no waking exactly as long as its window.
    private var awakeRow: some View {
        AdaptiveRow {
            rowTitle("Awake in between", symbol: "bed.double.fill", detail: awakeText)
                .accessibilityHidden(true)
        } control: {
            Stepper {
                Text("Awake in between, \(awakeText)")
            } onIncrement: {
                draft.setSlept(draft.asleep - 5 * 60)
            } onDecrement: {
                draft.setSlept(draft.asleep + 5 * 60)
            }
            .labelsHidden()
        }
        .padding(.vertical, 8)
        .frame(minHeight: Layout.rowHeight)
    }

    private func chip(_ text: String, spoken: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.pickupFootnote)
                .monospacedDigit()
                .foregroundStyle(Ink.text)
                .padding(.horizontal, 12)
                .frame(minWidth: Layout.minTarget, minHeight: Layout.minTarget)
                .background(Ink.control, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken)
    }

    private var divider: some View {
        Rectangle().fill(Ink.line).frame(height: 1)
    }

    // MARK: - Notes

    private var notes: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Note")
            TextField(
                "Anything worth remembering",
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
                Text(draft.kind == .nap ? "Delete nap" : "Delete night")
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
        opened = draft
    }

    /// Replaces the draft with the app's guess for the day it is filed under.
    /// With no guess — a day that is already taken, or one before there was
    /// anything to learn from — the plain default for the kind fills in, so the
    /// window never keeps the length of the kind that was just switched away.
    private func reseed(kind: SessionKind) {
        options = store.suggestions(kind: kind, day: draft.day)
        if let best = options.first {
            draft.apply(best)
            return
        }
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
        if let nightID, unchanged {
            store.markReviewed(nightID)
            dismiss()
            return
        }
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
