import AppKit
import SwiftUI

enum HistoryFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case notInserted
    case failed

    var id: String { rawValue }

    func matches(_ record: SavedDictation) -> Bool {
        switch self {
        case .all:
            return true
        case .notInserted:
            return record.historyStatus == .notInserted
        case .failed:
            return record.historyStatus == .failed || record.historyStatus == .interrupted
        }
    }

    func count(in records: [SavedDictation]) -> Int {
        records.filter(matches).count
    }

    func chipTitle(in records: [SavedDictation]) -> String {
        switch self {
        case .all:
            return String(localized: "All")
        case .notInserted:
            let count = count(in: records)
            return count > 0 ? String(localized: "Not inserted · \(count)") : String(localized: "Not inserted")
        case .failed:
            let count = count(in: records)
            return count > 0 ? String(localized: "Errors · \(count)") : String(localized: "Errors")
        }
    }
}

enum HistoryDayGrouping {
    struct DaySection: Identifiable {
        let date: Date
        let title: String
        let records: [SavedDictation]
        var id: Date { date }
    }

    static func dayTitle(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return String(localized: "Today")
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: "Yesterday")
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        if sameYear {
            return date.formatted(.dateTime.day().month(.wide))
        }
        return date.formatted(.dateTime.day().month(.wide).year())
    }

    static func sections(from records: [SavedDictation], now: Date = Date(), calendar: Calendar = .current) -> [DaySection] {
        var order: [Date] = []
        var grouped: [Date: [SavedDictation]] = [:]
        for record in records {
            let day = calendar.startOfDay(for: record.createdAt)
            if grouped[day] == nil {
                order.append(day)
                grouped[day] = []
            }
            grouped[day]?.append(record)
        }
        return order.map { day in
            DaySection(
                date: day,
                title: dayTitle(for: day, now: now, calendar: calendar),
                records: grouped[day] ?? []
            )
        }
    }
}

/// History of every dictation: newest first, searchable, with insertion
/// status and the app it was meant for. Never shows document content.
struct DictationsTab: View {
    @ObservedObject var state: AppState
    @ObservedObject var library: DictationLibrary
    @State private var selection: UUID?
    @State private var query = ""
    @State private var filter: HistoryFilter = .all
    @State private var showingRetentionSheet = false
    @State private var draftRetention: DictationRetention = .off
    @State private var pendingRetention: DictationRetention?
    @State private var pendingDelete: SavedDictation?
    @State private var pendingRetry: SavedDictation?
    #if FRAZIA_DEV_BENCHMARK
    @State private var comparingRecord: SavedDictation?
    #endif
    @State private var showOriginalText = false
    @State private var showDetails = false

    private var searched: [SavedDictation] {
        library.records.filter { HistorySearch.matches($0, query: query) }
    }
    private var visible: [SavedDictation] {
        searched.filter { filter.matches($0) }
    }
    private var selected: SavedDictation? {
        visible.first { $0.id == selection } ?? visible.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if TextInjector.hasPendingClipboard {
                InlineNotice(
                    tone: .attention,
                    text: String(localized: "Your clipboard has not been restored yet"),
                    action: (String(localized: "Restore"), {
                        if TextInjector.restorePendingClipboard() {
                            library.notice = String(localized: "Previous clipboard restored")
                        } else {
                            library.error = String(localized: "The previous clipboard could not be restored. Check clipboard access and try again.")
                        }
                    })
                )
            }
            if let error = library.error { InlineNotice(tone: .failure, text: error) }
            if let warning = library.warning { InlineNotice(tone: .attention, text: warning) }
            if let notice = library.notice { SettingCaption(notice) }

            if library.records.isEmpty {
                emptyState
            } else if visible.isEmpty {
                emptyFilterState
            } else {
                HSplitView {
                    list.frame(minWidth: 230, idealWidth: 260)
                    ScrollView {
                        if let record = selected {
                            detail(record).frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(String(localized: "Select a dictation"))
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.leading, 12)
                    .frame(minWidth: 220)
                }
            }

            Divider()
            retentionFooter
        }
        .padding(16)
        .task { await library.refresh() }
        .onChange(of: selection) { _ in
            showOriginalText = false
            showDetails = false
        }
        .sheet(isPresented: $showingRetentionSheet) {
            retentionSheet
        }
        #if FRAZIA_DEV_BENCHMARK
        .sheet(item: $comparingRecord) { record in
            ModelComparisonSheet(state: state, record: record)
        }
        #endif
        .confirmationDialog(String(localized: "Change saved dictations?"), isPresented: Binding(get: { pendingRetention != nil }, set: { if !$0 { pendingRetention = nil } })) {
            Button(pendingRetention == .off ? String(localized: "Delete Saved Dictations and Turn Off") : String(localized: "Change Saving"), role: pendingRetention == .off ? .destructive : nil) {
                if let value = pendingRetention { Task { await library.changeRetention(value) } }
                pendingRetention = nil
            }
        } message: {
            Text(pendingRetention == .off
                 ? String(localized: "This permanently deletes saved audio and text, including results kept in memory. Future dictations stay in memory until you quit.")
                 : String(localized: "Existing dictations older than the selected limit will be permanently deleted. Audio is kept for at most 24 hours. Saving new dictations uses an encryption key in Keychain."))
        }
        .confirmationDialog(String(localized: "Delete dictation?"), isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button(String(localized: "Delete Dictation"), role: .destructive) {
                if let record = pendingDelete { Task { await library.delete(record.id) } }
                pendingDelete = nil
            }
        } message: { Text(String(localized: "This permanently deletes this dictation's saved audio and text.")) }
        .confirmationDialog(String(localized: "Recognize this dictation again?"), isPresented: Binding(get: { pendingRetry != nil }, set: { if !$0 { pendingRetry = nil } })) {
            Button(String(localized: "Recognize Again")) {
                if let record = pendingRetry { state.retryDictation(record) }
                pendingRetry = nil
            }
        } message: {
            Text(String(localized: "Saved audio will be sent to the original provider and endpoint using your current API key. Provider charges may apply. The result will appear here for copying."))
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            TextField(String(localized: "Search"), text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 240)
            HStack(spacing: 6) {
                ForEach(HistoryFilter.allCases) { item in
                    let isSelected = filter == item
                    Button {
                        filter = item
                    } label: {
                        Text(item.chipTitle(in: searched))
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Tone.accent.color : .primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isSelected ? Tone.accent.fill : Color(nsColor: .controlBackgroundColor))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(isSelected ? Tone.accent.color : Color.secondary.opacity(0.25), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "waveform")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text(String(localized: "Your dictations will appear here"))
                .font(.headline)
            HStack(spacing: 6) {
                Text(String(localized: "Press"))
                    .foregroundStyle(.secondary)
                if let key = state.toggleHotkey {
                    KeyCap(key.keyCapDisplay)
                }
                Text(String(localized: "in any app or test it right here:"))
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            Button(String(localized: "Start Dictation")) { state.toggleDictation() }
                .disabled(state.phase != .idle)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyFilterState: some View {
        VStack(spacing: 10) {
            Spacer()
            Text(emptyFilterMessage)
                .foregroundStyle(.secondary)
            Button(String(localized: "Show All")) {
                filter = .all
                query = ""
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyFilterMessage: String {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "Nothing found")
        }
        switch filter {
        case .all:
            return String(localized: "Nothing found")
        case .notInserted:
            return String(localized: "All dictations were inserted into their target apps")
        case .failed:
            return String(localized: "No dictations with errors")
        }
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(HistoryDayGrouping.sections(from: visible)) { section in
                Section(section.title) {
                    ForEach(section.records) { record in
                        HistoryRow(record: record)
                            .tag(record.id)
                            .contextMenu {
                                Button(String(localized: "Paste")) { paste(record) }
                                    .disabled(record.bestText == nil || state.phase != .idle)
                                Button(String(localized: "Copy")) { Task { await library.copyText(record) } }
                                    .disabled(record.bestText == nil)
                                Divider()
                                Button(String(localized: "Delete…"), role: .destructive) { pendingDelete = record }
                                    .disabled(state.phase != .idle)
                            }
                    }
                }
            }
        }
        .onDeleteCommand { if let record = selected, state.phase == .idle { pendingDelete = record } }
        .onCopyCommand {
            guard let text = selected?.bestText else { return [] }
            return [NSItemProvider(object: text as NSString)]
        }
    }

    /// Hands focus back to the app the user came from, then pastes there.
    private func paste(_ record: SavedDictation) {
        NSApp.hide(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { state.paste(record) }
    }

    private func triggerRetry(_ record: SavedDictation) {
        if record.config.provider == .local {
            state.retryDictation(record)
        } else {
            pendingRetry = record
        }
    }

    private func detail(_ record: SavedDictation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StatusBadge(status: record.historyStatus)
                Text(HistoryRow.detailSubtitle(record))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            reasonNotices(for: record)

            VStack(alignment: .leading, spacing: 8) {
                Text(record.bestText ?? String(localized: "No text yet. You can recognize the saved audio again."))
                    .font(.system(size: 14))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if showOriginalText, let raw = record.rawText, raw != record.text {
                    Divider()
                    SettingCaption(String(localized: "Original recognized text"))
                    Text(raw)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
            )

            HStack(spacing: 8) {
                Button(pasteTitle) { paste(record) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(record.bestText == nil || state.phase != .idle)
                Button(String(localized: "Copy")) { Task { await library.copyText(record) } }
                    .disabled(record.bestText == nil)
                if record.audioBytes > 0 && !record.config.endpointWasRedacted {
                    Button(String(localized: "Recognize Again")) { triggerRetry(record) }
                        .disabled(state.phase != .idle)
                }
                #if FRAZIA_DEV_BENCHMARK
                if record.audioBytes > 0 && AppIdentity.isDevelopment() {
                    Button(String(localized: "Compare models…")) { comparingRecord = record }
                        .disabled(state.phase != .idle)
                }
                #endif
                Spacer()
                Menu("⋯") {
                    if record.rawText != nil && record.rawText != record.text {
                        Button(showOriginalText ? String(localized: "Hide Original Text") : String(localized: "Show Original Text")) {
                            showOriginalText.toggle()
                        }
                    }
                    Button(showDetails ? String(localized: "Hide Details") : String(localized: "Details")) {
                        showDetails.toggle()
                    }
                    Divider()
                    Button(String(localized: "Delete…"), role: .destructive) {
                        pendingDelete = record
                    }
                    .disabled(state.phase != .idle)
                }
                .menuIndicator(.hidden)
                .fixedSize()
            }

            SettingCaption(metaLine(for: record))

            if showDetails {
                VStack(alignment: .leading, spacing: 4) {
                    if let endpoint = record.config.endpoint {
                        SettingCaption(endpoint)
                    }
                    if record.repeatPastes > 0 {
                        SettingCaption(String(localized: "Pasted again \(record.repeatPastes) times"))
                    }
                    if record.duration > 0 {
                        SettingCaption(String(localized: "Recorded audio: \(record.duration, specifier: "%.1f") seconds"))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func reasonNotices(for record: SavedDictation) -> some View {
        if let outcome = record.insertionOutcome, outcome.isFailure {
            InlineNotice(
                tone: record.historyStatus == .interrupted ? .failure : .attention,
                text: outcome.message
            )
        }
        if let code = record.failureCode, let speech = SpeechRecognitionFailure(code: code) {
            InlineNotice(
                tone: .attention,
                text: "\(speech.localizedDescription) \(speech.recoveryHint)",
                action: (String(localized: "Open Microphone"), { state.settingsTab = .microphone })
            )
        }
        if record.failureCode == "speech-review" {
            InlineNotice(
                tone: .attention,
                text: SpeechRecognition.reviewMessage,
                action: (String(localized: "Open Microphone"), { state.settingsTab = .microphone })
            )
        }
        if let code = record.failureCode,
           code.hasPrefix("audio-"), let reason = AudioInterruption(rawValue: String(code.dropFirst(6))) {
            InlineNotice(
                tone: .attention,
                text: reason.message
            )
        }
        if record.isPartial {
            InlineNotice(
                tone: .attention,
                text: String(localized: "Only the last confirmed portion of the audio is available.")
            )
        }
    }

    private func metaLine(for record: SavedDictation) -> String {
        var parts = [
            "\(record.config.provider.shortLabel) · \(record.config.model)",
            record.config.language.uppercased(),
        ]
        if record.audioBytes > 0 {
            let elapsed = Date().timeIntervalSince(record.createdAt)
            let remainingHours = max(1, Int(ceil((24 * 3600 - elapsed) / 3600)))
            parts.append(String(localized: "Audio available (\(remainingHours)h left)"))
        }
        if !record.isDurable {
            parts.append(String(localized: "Kept until quit"))
        }
        return parts.joined(separator: " · ")
    }

    private var retentionFooter: some View {
        HStack {
            SettingCaption(retentionSummary)
            Spacer()
            Button(String(localized: "Change…")) {
                draftRetention = library.retention
                showingRetentionSheet = true
            }
            .buttonStyle(.link)
            .font(.caption)
            .disabled(state.phase != .idle)
        }
    }

    private var retentionSummary: String {
        switch library.retention {
        case .off:
            return String(localized: "Dictations are kept only until you quit Frazia")
        default:
            return String(localized: "Saved on disk: \(library.retention.title) · Encrypted, audio deleted after 24 hours")
        }
    }

    private var retentionSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Dictation Storage"))
                .font(.headline)
            Picker(String(localized: "Keep dictations"), selection: $draftRetention) {
                ForEach(DictationRetention.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            SettingCaption(String(localized: "Saving is off by default. When enabled, audio and text are encrypted on this Mac using a key in Keychain, and audio is deleted after 24 hours."))
            HStack {
                Spacer()
                Button(String(localized: "Cancel")) {
                    showingRetentionSheet = false
                }
                Button(String(localized: "Save")) {
                    showingRetentionSheet = false
                    if draftRetention != library.retention {
                        pendingRetention = draftRetention
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var pasteTitle: String {
        guard let key = state.pasteLastHotkey?.display else { return String(localized: "Paste") }
        return String(localized: "Paste") + " " + key
    }
}

private struct HistoryRow: View {
    let record: SavedDictation
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.title(record))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(Self.subtitle(record))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            StatusBadge(status: record.historyStatus)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    static func title(_ record: SavedDictation) -> String {
        if let text = record.bestText {
            return firstLine(text)
        }
        if record.audioBytes > 0 {
            return String(localized: "Audio \(formatDuration(record.duration)) · no text")
        }
        return record.status.title
    }

    static func formatDuration(_ duration: TimeInterval) -> String {
        let total = max(0, Int(duration.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? text
    }

    static func subtitle(_ record: SavedDictation) -> String {
        var parts = [record.createdAt.formatted(date: .omitted, time: .shortened)]
        if let app = record.targetApp?.name { parts.append(app) }
        if let text = record.bestText {
            parts.append(String(localized: "\(AppState.wordCount(text)) words"))
        } else if record.duration > 0 {
            parts.append(formatDuration(record.duration))
        }
        return parts.joined(separator: " · ")
    }

    static func detailSubtitle(_ record: SavedDictation) -> String {
        var parts = [record.createdAt.formatted(date: .abbreviated, time: .shortened)]
        if let app = record.targetApp?.name { parts.append(app) }
        if let text = record.bestText { parts.append(String(localized: "\(AppState.wordCount(text)) words")) }
        return parts.joined(separator: " · ")
    }
}

/// Local, case-insensitive search that treats ё and е alike.
enum HistorySearch {
    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ё", with: "е")
    }

    static func matches(_ record: SavedDictation, query: String) -> Bool {
        let needle = normalize(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return true }
        return [record.text, record.rawText, record.targetApp?.name].contains { candidate in
            candidate.map { normalize($0).contains(needle) } ?? false
        }
    }
}
