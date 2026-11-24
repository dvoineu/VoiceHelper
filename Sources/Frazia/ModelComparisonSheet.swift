#if FRAZIA_DEV_BENCHMARK
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Dev-only side-by-side comparison sheet for testing downloaded local speech and cleanup
/// models on the exact same recording (saved dictation, imported audio, or recorded live).
struct ModelComparisonSheet: View {
    @ObservedObject var state: AppState
    let record: SavedDictation?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var models = ModelStore.shared

    struct ComparisonItem: Identifiable {
        let id = UUID()
        let title: String
        let subtitle: String
        let modelID: String
        let secondaryModelID: String?
        let applyCleanup: Bool
        var status: Status = .pending
        var rawText: String = ""
        var finalText: String = ""
        var secondaryText: String? = nil
        var asrSeconds: Double = 0
        var cleanupSeconds: Double = 0

        enum Status {
            case pending
            case running
            case done
            case failed(String)
        }
    }

    @State private var selectedModelIDs: Set<String> = []
    @State private var includeCleanupPass = false
    @State private var includeCrossCheck = false
    @State private var cleanupMode: TextCleanupMode = .fixErrors
    @State private var items: [ComparisonItem] = []
    @State private var isRunning = false
    @State private var runTask: Task<Void, Never>?

    // Live / imported clip state (persisted to VoiceHelper-Dev/BenchmarkClips/last-test-clip.wav).
    @State private var recorder: AudioRecorder?
    @State private var isRecordingClip = false
    @State private var liveClip: AudioRecorder.Recording?
    @State private var clipSourceName: String = ""
    @State private var loadError: String?
    @State private var copiedItemID: UUID?
    @State private var exportNotice: String?

    private var downloadedSpeech: [ModelStore.LocalModel] {
        models.downloadedSpeechModels
    }

    private var downloadedCleanupModel: ModelStore.LocalModel? {
        if let selected = models.model(for: state.cleanupModelID), models.isDownloaded(selected.id) {
            return selected
        }
        return models.cleanupRows.first(where: \.isDownloaded)?.model
    }

    private var activeLanguage: String {
        record?.config.language ?? state.languageCode
    }

    private var hasAudio: Bool {
        record != nil || liveClip != nil
    }

    private var hasFinishedResults: Bool {
        items.contains {
            if case .done = $0.status { return true }
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if record == nil {
                        liveRecorderBox
                    }
                    if let loadError {
                        InlineNotice(tone: .failure, text: loadError)
                    }
                    if let exportNotice {
                        InlineNotice(tone: .neutral, text: exportNotice)
                    }
                    modelSelector
                    if !items.isEmpty {
                        Divider()
                        resultsSection
                    }
                }
                .padding(.vertical, 2)
            }
            Divider()
            footer
        }
        .padding(18)
        .frame(minWidth: 680, minHeight: 540)
        .onAppear {
            models.refresh()
            if selectedModelIDs.isEmpty {
                selectedModelIDs = Set(downloadedSpeech.map(\.id))
            }
            if state.textCleanupMode != .off {
                cleanupMode = state.textCleanupMode
                includeCleanupPass = downloadedCleanupModel != nil
            }
            if record == nil && liveClip == nil {
                restoreLastSavedClip()
            }
        }
        .onChange(of: models.rows.map(\.isDownloaded)) { _ in
            // Auto-include newly finished downloads without resetting existing selections.
            for model in downloadedSpeech where !selectedModelIDs.contains(model.id) {
                selectedModelIDs.insert(model.id)
            }
        }
        .onDisappear {
            cancelAll()
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Compare Local Models"))
                    .font(.headline)
                if let record {
                    let seconds = String(format: "%.1f", record.duration)
                    SettingCaption(String(localized: "Saved recording (\(seconds) s) · Language: \(activeLanguage.uppercased())"))
                } else {
                    SettingCaption(String(localized: "Record a short phrase and compare your downloaded models side by side."))
                }
            }
            Spacer()
            if record == nil {
                Picker(String(localized: "Dictation language"), selection: $state.languageCode) {
                    ForEach(LanguageChoice.all) { language in
                        Text(language.name).tag(language.code)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
                .disabled(isRunning)
            }
            Button(String(localized: "Close")) {
                cancelAll()
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
    }

    private var liveRecorderBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    toggleLiveRecording()
                } label: {
                    Label(
                        isRecordingClip
                            ? String(localized: "Stop Recording")
                            : String(localized: "Record Test Phrase"),
                        systemImage: isRecordingClip ? "stop.circle.fill" : "mic.circle.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(isRecordingClip ? .red : .accentColor)
                .disabled(isRunning)

                Button(String(localized: "Open Audio…")) {
                    openAudioFile()
                }
                .disabled(isRunning || isRecordingClip)

                if liveClip != nil {
                    Button(String(localized: "Save Audio…")) {
                        saveAudioFile()
                    }
                    .disabled(isRunning || isRecordingClip)
                }

                Spacer()
            }

            if isRecordingClip {
                Text(String(localized: "Listening…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if let clip = liveClip {
                let seconds = String(format: "%.1f", clip.duration)
                if clipSourceName.isEmpty {
                    Text(String(localized: "Recorded \(seconds) s — ready to compare"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text(String(localized: "Audio: \(clipSourceName) (\(seconds) s) — ready to compare"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(String(localized: "Speak a phrase in Russian or mixed Russian/English."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }

    private var modelSelector: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Models to test"))
                .font(.subheadline.weight(.semibold))

            if downloadedSpeech.isEmpty {
                InlineNotice(
                    tone: .attention,
                    text: String(localized: "Download at least one local speech model in Settings → Recognition first.")
                )
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(downloadedSpeech) { model in
                        Toggle(isOn: Binding(
                            get: { selectedModelIDs.contains(model.id) },
                            set: { on in
                                if on { selectedModelIDs.insert(model.id) }
                                else { selectedModelIDs.remove(model.id) }
                            }
                        )) {
                            HStack(spacing: 6) {
                                Text(model.displayName)
                                if let engine = model.engine {
                                    Text(engine.badge)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                                }
                            }
                        }
                        .disabled(isRunning)
                    }
                }
            }

            if let cleanup = downloadedCleanupModel {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(
                        String(localized: "Also run text cleanup with \(cleanup.displayName)"),
                        isOn: $includeCleanupPass
                    )
                    .disabled(isRunning)

                    if includeCleanupPass || includeCrossCheck {
                        Picker(String(localized: "Cleanup mode"), selection: $cleanupMode) {
                            Text(TextCleanupMode.fixErrors.title).tag(TextCleanupMode.fixErrors)
                            Text(TextCleanupMode.polish.title).tag(TextCleanupMode.polish)
                        }
                        .pickerStyle(.segmented)
                        .disabled(isRunning)
                    }

                    if selectedModelIDs.count >= 2 {
                        Toggle(
                            String(localized: "Add combined cross-check passes (all selected pairs → \(cleanup.displayName))"),
                            isOn: $includeCrossCheck
                        )
                        .disabled(isRunning)
                    }
                }
            } else {
                SettingCaption(String(localized: "Download Qwen 3.5 under Text cleanup to also compare cleaned and cross-checked outputs."))
            }
        }
    }

    private var resultsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Comparison results"))
                .font(.subheadline.weight(.semibold))

            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).fontWeight(.medium)
                            Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        switch item.status {
                        case .pending:
                            Text(String(localized: "Queued"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        case .running:
                            ProgressView().controlSize(.small)
                        case .done:
                            let timing = timingLabel(for: item)
                            Text(timing)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button(copiedItemID == item.id ? String(localized: "Copied") : String(localized: "Copy")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(item.finalText, forType: .string)
                                copiedItemID = item.id
                            }
                            .controlSize(.small)
                        case .failed:
                            StatusBadge(String(localized: "Failed"), tone: .failure)
                        }
                    }

                    switch item.status {
                    case .done:
                        Text(item.finalText)
                            .font(.system(size: 13.5))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if item.applyCleanup && !item.rawText.isEmpty && item.rawText != item.finalText {
                            Text(String(localized: "Raw: \(item.rawText)"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        if let second = item.secondaryText, !second.isEmpty {
                            Text(String(localized: "Second model: \(second)"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    case .failed(let message):
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    default:
                        EmptyView()
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
                )
            }
        }
    }

    private var footer: some View {
        HStack {
            if isRunning {
                Button(String(localized: "Stop")) {
                    runTask?.cancel()
                    isRunning = false
                }
            }
            if hasFinishedResults && !isRunning {
                Button(String(localized: "Export Report")) {
                    exportReport()
                }
            }
            Spacer()
            Button(String(localized: "Run Comparison")) {
                startComparison()
            }
            .buttonStyle(.borderedProminent)
            .disabled(isRunning || isRecordingClip || !hasAudio || selectedModelIDs.isEmpty)
        }
    }

    private func timingLabel(for item: ComparisonItem) -> String {
        let total = String(format: "%.2f", item.asrSeconds + item.cleanupSeconds)
        if item.cleanupSeconds > 0 {
            let asr = String(format: "%.2f", item.asrSeconds)
            let clean = String(format: "%.2f", item.cleanupSeconds)
            return "\(asr)s + \(clean)s = \(total)s"
        }
        return "\(total)s"
    }

    private func restoreLastSavedClip() {
        let url = BenchmarkStorage.lastClipURL
        guard FileManager.default.fileExists(atPath: url.path),
              let restored = AudioEncoding.readWAV(url) else { return }
        liveClip = restored
        clipSourceName = url.lastPathComponent
    }

    private func toggleLiveRecording() {
        loadError = nil
        exportNotice = nil
        if isRecordingClip {
            if let recorded = recorder?.stop() {
                liveClip = recorded
                clipSourceName = BenchmarkStorage.lastClipURL.lastPathComponent
                try? AudioEncoding.writeWAV(samples: recorded.samples, to: BenchmarkStorage.lastClipURL)
            }
            recorder = nil
            isRecordingClip = false
        } else {
            let rec = AudioRecorder()
            rec.inputDeviceID = state.audioDevices.currentInput?.id
            do {
                try rec.start()
                recorder = rec
                isRecordingClip = true
            } catch {
                loadError = error.localizedDescription
            }
        }
    }

    private func openAudioFile() {
        loadError = nil
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wav, .mpeg4Audio, .mp3, .aiff, .audio]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            guard let decoded = await AudioEncoding.readAudioFile(url) else {
                loadError = SpeechRecognitionFailure.invalid.localizedDescription
                return
            }
            liveClip = decoded
            clipSourceName = url.lastPathComponent
            try? AudioEncoding.writeWAV(samples: decoded.samples, to: BenchmarkStorage.lastClipURL)
        }
    }

    private func saveAudioFile() {
        guard let clip = liveClip else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = "test-phrase.wav"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try AudioEncoding.writeWAV(samples: clip.samples, to: url)
            exportNotice = String(localized: "Audio saved: \(url.lastPathComponent)")
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func exportReport() {
        let sampleName = record != nil ? "saved-dictation" : (clipSourceName.isEmpty ? "test-clip" : clipSourceName)
        let audioSecs = record?.duration ?? liveClip?.duration ?? 0
        let cleanup = downloadedCleanupModel
        let entries: [BenchmarkEntry] = items.compactMap { item in
            guard case .done = item.status else { return nil }
            let primaryModel = models.model(for: item.modelID)
            let secondaryModel = item.secondaryModelID.flatMap { models.model(for: $0) }
            return BenchmarkEntry(
                id: item.id.uuidString,
                sampleName: sampleName,
                audioSeconds: audioSecs,
                label: item.title,
                primaryModelID: item.modelID,
                primaryModelName: primaryModel?.displayName ?? item.modelID,
                primaryEngine: item.secondaryModelID != nil ? "Cross-check" : (primaryModel?.engine?.title ?? ""),
                secondaryModelID: item.secondaryModelID,
                secondaryModelName: secondaryModel?.displayName,
                cleanupModelID: item.applyCleanup ? cleanup?.id : nil,
                cleanupModelName: item.applyCleanup ? cleanup?.displayName : nil,
                cleanupMode: item.applyCleanup ? cleanupMode.rawValue : TextCleanupMode.off.rawValue,
                language: activeLanguage,
                usedCustomWords: !state.customWords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                usedVADChunking: true,
                rawText: item.rawText,
                secondaryText: item.secondaryText,
                finalText: item.finalText,
                asrSeconds: item.asrSeconds,
                cleanupSeconds: item.cleanupSeconds,
                totalSeconds: item.asrSeconds + item.cleanupSeconds,
                error: nil,
                score: nil
            )
        }
        guard !entries.isEmpty else { return }
        let hw = MacHardware.current
        let report = BenchmarkReport(
            generatedAtISO: ISO8601DateFormatter().string(from: Date()),
            machineChip: hw.chipName,
            memoryGB: hw.memoryGB,
            customWords: state.customWords,
            references: [:],
            entries: entries
        )
        do {
            let dir = BenchmarkStorage.newReportDirectory()
            let files = try BenchmarkReportWriter.write(report, to: dir)
            NSWorkspace.shared.open(files.html)
            exportNotice = String(localized: "Report exported: \(dir.lastPathComponent)")
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func startComparison() {
        loadError = nil
        exportNotice = nil
        copiedItemID = nil

        let chosen = downloadedSpeech.filter { selectedModelIDs.contains($0.id) }
        guard !chosen.isEmpty else { return }

        let cleanup = downloadedCleanupModel
        var plan: [ComparisonItem] = []
        for model in chosen {
            plan.append(ComparisonItem(
                title: model.displayName,
                subtitle: model.engine?.title ?? "",
                modelID: model.id,
                secondaryModelID: nil,
                applyCleanup: false
            ))
            if includeCleanupPass, let cleanup {
                plan.append(ComparisonItem(
                    title: "\(model.displayName) + \(cleanup.displayName)",
                    subtitle: cleanupMode.title,
                    modelID: model.id,
                    secondaryModelID: nil,
                    applyCleanup: true
                ))
            }
        }
        if includeCrossCheck, chosen.count >= 2, let cleanup {
            for i in 0..<chosen.count {
                for j in (i + 1)..<chosen.count {
                    let first = chosen[i]
                    let second = chosen[j]
                    plan.append(ComparisonItem(
                        title: "\(first.displayName) + \(second.displayName) → \(cleanup.displayName)",
                        subtitle: String(localized: "Cross-check arbitration"),
                        modelID: first.id,
                        secondaryModelID: second.id,
                        applyCleanup: true
                    ))
                }
            }
        }

        items = plan
        isRunning = true

        let language = activeLanguage
        let customWords = state.customWords
        let trimSilence = state.vadTrimSilenceEnabled
        let cleanupID = cleanup?.id
        let mode = cleanupMode

        runTask = Task { @MainActor in
            defer { isRunning = false }
            let recording: AudioRecorder.Recording
            do {
                if let record {
                    guard let store = state.dictations.store else {
                        loadError = SessionStoreError.missing.localizedDescription
                        return
                    }
                    recording = try await store.audio(record.id)
                } else if let liveClip {
                    recording = liveClip
                } else {
                    return
                }
            } catch {
                loadError = error.localizedDescription
                return
            }

            for index in items.indices {
                if Task.isCancelled { break }
                items[index].status = .running
                let item = items[index]
                let config = LocalPipelineConfig(
                    modelID: item.modelID,
                    language: language,
                    customWords: customWords,
                    trimSilence: trimSilence,
                    cleanupMode: item.applyCleanup ? mode : .off,
                    cleanupModelID: item.applyCleanup ? cleanupID : nil,
                    secondaryModelID: item.secondaryModelID,
                    useWhisperBeamSearch: LocalTranscriptionPipeline.shouldUseBeamSearch(for: item.modelID)
                )
                do {
                    let result = try await LocalTranscriptionPipeline.run(
                        samples: recording.samples,
                        config: config
                    )
                    items[index].rawText = result.rawText
                    items[index].finalText = result.finalText
                    items[index].secondaryText = result.secondaryText
                    items[index].asrSeconds = result.asrDuration
                    items[index].cleanupSeconds = result.cleanupDuration
                    items[index].status = .done
                } catch is CancellationError {
                    items[index].status = .pending
                    break
                } catch {
                    items[index].status = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func cancelAll() {
        runTask?.cancel()
        runTask = nil
        if isRecordingClip {
            recorder?.cancel()
            recorder = nil
            isRecordingClip = false
        }
        isRunning = false
    }
}
#endif
