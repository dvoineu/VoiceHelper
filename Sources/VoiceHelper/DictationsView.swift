import SwiftUI

struct DictationsTab: View {
    @ObservedObject var state: AppState
    @ObservedObject var library: DictationLibrary
    @State private var selection: UUID?
    @State private var pendingRetention: DictationRetention?
    @State private var pendingDelete: SavedDictation?
    @State private var pendingRetry: SavedDictation?

    private var selected: SavedDictation? { library.records.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Save dictations", selection: Binding(get: { library.retention }, set: { pendingRetention = $0 })) {
                ForEach(DictationRetention.allCases) { Text($0.title).tag($0) }
            }
            .disabled(state.phase != .idle)
            Text("Saving is off by default. When enabled, audio and text are encrypted on this Mac. Audio expires after 24 hours. Nothing is recognized or inserted automatically when VoiceHelper opens.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = library.error { Text(error).font(.caption).foregroundColor(.red) }
            if let warning = library.warning { Text(warning).font(.caption).foregroundColor(.orange) }
            if let notice = library.notice { Text(notice).font(.caption).foregroundColor(.secondary) }
            HSplitView {
                List(library.records, selection: $selection) { record in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.createdAt, style: .date).font(.headline)
                        Text(record.createdAt, style: .time).font(.caption)
                        Text(record.displayStatus).font(.caption).foregroundColor(.secondary)
                        if !record.isDurable { Text("Memory only").font(.caption).foregroundColor(.orange) }
                    }.tag(record.id)
                }.frame(minWidth: 160, idealWidth: 170, maxWidth: 210)
                ScrollView {
                    if let record = selected {
                        detail(record).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(library.records.isEmpty ? "No dictations yet" : "Select a dictation").font(.headline)
                            Text("Failed and interrupted dictations appear here. With saving off, results are kept only until VoiceHelper quits.")
                                .foregroundColor(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(.leading, 10)
            }
            HStack {
                Button("Refresh") { Task { await library.refresh() } }
                if TextInjector.hasPendingClipboard {
                    Button("Restore Previous Clipboard") {
                        if TextInjector.restorePendingClipboard() { library.notice = nil }
                        else { library.error = String(localized: "The previous clipboard could not be restored. Check clipboard access and try again.") }
                    }
                }
                Spacer()
                Button(state.phase == .recording ? "Stop Dictation" : "Start Dictation") { state.handleTogglePressed() }
                    .disabled(state.phase != .idle && state.phase != .recording)
                if state.phase != .idle { Button("Cancel Dictation") { state.cancelDictation() } }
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

    private func detail(_ record: SavedDictation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(record.displayStatus).font(.headline)
            if let outcome = record.insertionOutcome { Text(outcome.message).font(.caption).foregroundColor(.secondary) }
            Text("\(record.config.provider.shortLabel) · \(record.config.model) · \(record.config.language)").font(.caption).textSelection(.enabled)
            if let endpoint = record.config.endpoint { Text(endpoint).font(.caption).textSelection(.enabled) }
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
            if record.failureCode == "insertion" { Text("Insertion failed. Check the destination before copying the text below.").font(.caption).foregroundColor(.orange) }
            if !record.isDurable { Text("Copy this text before quitting VoiceHelper.").font(.caption).foregroundColor(.orange) }
            Text(record.text ?? record.rawText ?? String(localized: "No text yet. You can recognize the saved audio again."))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button("Copy Text") { Task { await library.copyText(record) } }
                    .disabled((record.text ?? record.rawText ?? "").isEmpty)
                Button("Recognize Again…") { pendingRetry = record }
                    .disabled(state.phase != .idle || record.audioBytes == 0 || record.config.endpointWasRedacted)
            }
            Button("Delete Dictation…", role: .destructive) { pendingDelete = record }.disabled(state.phase != .idle)
        }
    }
}
