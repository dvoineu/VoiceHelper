import AppKit
import SwiftUI

/// History of every dictation: newest first, searchable, with insertion
/// status and the app it was meant for. Never shows document content.
struct DictationsTab: View {
    @ObservedObject var state: AppState
    @ObservedObject var library: DictationLibrary
    @State private var selection: UUID?
    @State private var query = ""
    @State private var pendingRetention: DictationRetention?
    @State private var pendingDelete: SavedDictation?
    @State private var pendingRetry: SavedDictation?

    private var visible: [SavedDictation] { library.records.filter { HistorySearch.matches($0, query: query) } }
    private var selected: SavedDictation? { library.records.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let error = library.error { Text(error).font(.caption).foregroundColor(.red) }
            if let warning = library.warning { Text(warning).font(.caption).foregroundColor(.orange) }
            if let notice = library.notice { Text(notice).font(.caption).foregroundColor(.secondary) }
            if library.records.isEmpty {
                emptyState
            } else {
                HSplitView {
                    list.frame(minWidth: 220, idealWidth: 260)
                    ScrollView {
                        if let record = selected {
                            detail(record).frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(visible.isEmpty ? "Nothing found" : "Select a dictation")
                                .foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(.leading, 10)
                }
            }
        }
        .padding(16)
        .task { await library.refresh() }
        .confirmationDialog("Change saved dictations?", isPresented: Binding(get: { pendingRetention != nil }, set: { if !$0 { pendingRetention = nil } })) {
            Button(pendingRetention == .off ? "Delete Saved Dictations and Turn Off" : "Change Saving", role: pendingRetention == .off ? .destructive : nil) {
                if let value = pendingRetention { Task { await library.changeRetention(value) } }
                pendingRetention = nil
            }
        } message: {
            Text(pendingRetention == .off
                 ? "This permanently deletes saved audio and text, including results kept in memory. Future dictations stay in memory until you quit."
                 : "Existing dictations older than the selected limit will be permanently deleted. Audio is kept for at most 24 hours. Saving new dictations uses an encryption key in Keychain.")
        }
        .confirmationDialog("Delete dictation?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete Dictation", role: .destructive) {
                if let record = pendingDelete { Task { await library.delete(record.id) } }
                pendingDelete = nil
            }
        } message: { Text("This permanently deletes this dictation's saved audio and text.") }
        .confirmationDialog("Recognize this dictation again?", isPresented: Binding(get: { pendingRetry != nil }, set: { if !$0 { pendingRetry = nil } })) {
            Button("Recognize Again") {
                if let record = pendingRetry { state.retryDictation(record) }
                pendingRetry = nil
            }
        } message: {
            if let record = pendingRetry, record.config.provider != .local {
                Text("Saved audio will be sent to the original provider and endpoint using your current API key. Provider charges may apply. The result will appear here for copying.")
            } else {
                Text("Saved audio will be recognized on this Mac using the original model and language. The result will appear here for copying.")
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            TextField("Search", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
            Spacer()
            if TextInjector.hasPendingClipboard {
                Button("Restore Previous Clipboard") {
                    if TextInjector.restorePendingClipboard() { library.notice = String(localized: "Previous clipboard restored") }
                    else { library.error = String(localized: "The previous clipboard could not be restored. Check clipboard access and try again.") }
                }
                .help("Puts back what was on the clipboard before the last unconfirmed paste.")
            }
            Picker("Keep", selection: Binding(get: { library.retention }, set: { pendingRetention = $0 })) {
                ForEach(DictationRetention.allCases) { Text($0.title).tag($0) }
            }
            .fixedSize()
            .disabled(state.phase != .idle)
            .help("Saving is off by default. When enabled, audio and text are encrypted on this Mac and audio expires after 24 hours.")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "text.bubble").font(.system(size: 28)).foregroundColor(.secondary)
            Text(emptyMessage).multilineTextAlignment(.center).foregroundColor(.secondary)
            Button("Start Dictation") { state.handleTogglePressed() }.disabled(state.phase != .idle)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyMessage: String {
        guard let key = state.toggleHotkey?.display else { return String(localized: "Your dictations will appear here.") }
        return String(localized: "Your dictations will appear here. Press \(key) to start.")
    }

    private var list: some View {
        List(visible, selection: $selection) { record in
            HistoryRow(record: record).tag(record.id)
                .contextMenu {
                    Button("Paste") { paste(record) }.disabled(record.bestText == nil || state.phase != .idle)
                    Button("Copy") { Task { await library.copyText(record) } }.disabled(record.bestText == nil)
                    Divider()
                    Button("Delete…", role: .destructive) { pendingDelete = record }.disabled(state.phase != .idle)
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

    private func detail(_ record: SavedDictation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                StatusBadge(status: record.historyStatus)
                Text(HistoryRow.subtitle(record)).font(.caption).foregroundColor(.secondary)
            }
            Text(record.bestText ?? String(localized: "No text yet. You can recognize the saved audio again."))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button(pasteTitle) { paste(record) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(record.bestText == nil || state.phase != .idle)
                Button("Copy") { Task { await library.copyText(record) } }
                    .disabled(record.bestText == nil)
                Button("Recognize Again…") { pendingRetry = record }
                    .disabled(state.phase != .idle || record.audioBytes == 0 || record.config.endpointWasRedacted)
                Spacer()
                Button("Delete…", role: .destructive) { pendingDelete = record }.disabled(state.phase != .idle)
            }
            if let outcome = record.insertionOutcome, outcome.isFailure {
                Text(outcome.message).font(.caption).foregroundColor(.secondary)
            }
            if record.repeatPastes > 0 {
                Text("Pasted again \(record.repeatPastes) times").font(.caption).foregroundColor(.secondary)
            }
            if record.rawText != nil, record.rawText != record.text, let raw = record.rawText {
                DisclosureGroup("Original recognized text") {
                    Text(raw).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.caption)
            }
            Text("\(record.config.provider.shortLabel) · \(record.config.model) · \(record.config.language)").font(.caption).foregroundColor(.secondary).textSelection(.enabled)
            if let endpoint = record.config.endpoint { Text(endpoint).font(.caption).foregroundColor(.secondary).textSelection(.enabled) }
            if record.isPartial { Text("Only the last confirmed portion of the audio is available.").font(.caption).foregroundColor(.orange) }
            if let code = record.failureCode, let speech = SpeechRecognitionFailure(code: code) {
                Text(speech.localizedDescription).font(.caption).foregroundColor(.orange)
                Text(speech.recoveryHint).font(.caption).foregroundColor(.secondary)
                Button("Check Microphone") { state.settingsTab = .recognition }
            }
            if record.failureCode == "speech-review" {
                Text(SpeechRecognition.reviewMessage).font(.caption).foregroundColor(.orange)
                Button("Check Microphone") { state.settingsTab = .recognition }
            }
            if let code = record.failureCode,
               code.hasPrefix("audio-"), let reason = AudioInterruption(rawValue: String(code.dropFirst(6))) {
                Text(reason.message).font(.caption).foregroundColor(.orange)
                Text("Recorded audio: \(record.duration, specifier: "%.1f") seconds. Use Recognize Again to recover the available portion.")
                    .font(.caption).foregroundColor(.secondary)
            }
            if !record.isDurable { Text("Kept in memory until VoiceHelper quits.").font(.caption).foregroundColor(.secondary) }
        }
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
                Text(record.bestText.map(Self.firstLine) ?? record.status.title)
                    .lineLimit(1).truncationMode(.tail)
                Text(Self.subtitle(record)).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            StatusBadge(status: record.historyStatus)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? text
    }

    static func subtitle(_ record: SavedDictation) -> String {
        var parts = [record.createdAt.formatted(date: .omitted, time: .shortened)]
        if !Calendar.current.isDateInToday(record.createdAt) {
            parts[0] = record.createdAt.formatted(date: .abbreviated, time: .shortened)
        }
        if let app = record.targetApp?.name { parts.append(app) }
        if let text = record.bestText { parts.append(String(localized: "\(AppState.wordCount(text)) words")) }
        return parts.joined(separator: " · ")
    }
}

private struct StatusBadge: View {
    let status: SavedDictation.HistoryStatus
    var body: some View {
        Text(status.title)
            .font(.caption2.weight(.medium))
            .foregroundColor(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.12)))
    }
    private var color: Color {
        switch status {
        case .inserted: return .green
        case .notInserted: return .orange
        case .interrupted, .failed: return .red
        case .unconfirmed, .inProgress, .ready: return .secondary
        }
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
