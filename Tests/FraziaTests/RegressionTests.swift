import XCTest
import AppKit
import Security
import Carbon
import Combine
@testable import Frazia

final class RegressionTests: XCTestCase {
    @MainActor
    func testMenuHasBrandingAndDisablesStartDuringTranscription() {
        let state = AppState(recorder: FakeRecorder(), systemIntegration: false)
        let delegate = AppDelegate(state: state)
        let menu = NSMenu()
        delegate.menuWillOpen(menu)
        XCTAssertEqual(menu.items.first?.title, "Start Dictation")
        XCTAssertEqual(menu.items.first?.keyEquivalent, " ")
        XCTAssertNotNil(menu.items.first(where: { $0.title == "Settings…" }))
        XCTAssertNotNil(menu.items.first(where: { $0.title == "Quit Frazia" }))
        XCTAssertNil(menu.items.first(where: { $0.title == "Restore Previous Clipboard" }))
        state.phase = .transcribing
        delegate.menuWillOpen(menu)
        let transcribing = menu.items.first(where: { $0.title == "Recognizing…" })
        XCTAssertEqual(transcribing?.isEnabled, false)
        XCTAssertFalse(menu.autoenablesItems)
        XCTAssertNotNil(menu.items.first(where: { $0.title == "Cancel Dictation" && $0.isEnabled }))
        state.phase = .inserting
        delegate.menuWillOpen(menu)
        XCTAssertNotNil(menu.items.first(where: { $0.title == "Inserting text…" && !$0.isEnabled }))
        XCTAssertNotNil(menu.items.first(where: { $0.title == "Cancel Dictation" && $0.isEnabled }))
        let edit = delegate.makeMainMenu().items.first(where: { $0.title == "Edit" })?.submenu
        XCTAssertNotNil(edit?.items.first(where: { $0.action == #selector(NSText.paste(_:)) && $0.keyEquivalent == "v" }))
        XCTAssertNotNil(edit?.items.first(where: { $0.action == #selector(NSText.selectAll(_:)) && $0.keyEquivalent == "a" }))
    }

    @MainActor
    func testCancelledPermissionRequestCannotStartRecorder() async {
        let recorder = FakeRecorder()
        let permission = PendingPermission()
        let state = AppState(recorder: recorder, requestMicrophone: { await permission.request() }, systemIntegration: false)
        state.startDictation()
        while permission.continuation == nil { await Task.yield() }
        state.cancelDictation()
        permission.resolve(true)
        await state.waitForStartup()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(recorder.startCount, 0)
    }

    func testStreamingErrorDuringFinishIsThrown() async throws {
        let transport = FakeTransport()
        let stream = DeepgramStream(config: .init(apiKey: "fixture", model: "nova-3", language: "en"), makeTransport: { _ in transport })
        try stream.connect()
        let completion = Task { try await stream.finish() }
        while !transport.sentClose { await Task.yield() }
        transport.emit(#"{"type":"Error","description":"fixture failure"}"#)
        do { _ = try await completion.value; XCTFail("Server error was swallowed") }
        catch { XCTAssertTrue(error.localizedDescription.contains("fixture failure")) }
    }

    func testStreamingFlushOrdersAudioBeforeCloseAndIgnoresEmptyPackets() async throws {
        let transport = FakeTransport()
        let stream = DeepgramStream(config: .init(apiKey: "fixture", model: "nova-3", language: "en"), makeTransport: { _ in transport })
        try stream.connect()
        stream.send(Data([1, 2]))
        stream.send(Data())
        stream.send(Data([3, 4]))
        let completion = Task { try await stream.finish() }
        while !transport.sentClose { await Task.yield() }
        XCTAssertEqual(transport.audio, [Data([1, 2]), Data([3, 4])])
        transport.emit(#"{"type":"Results","is_final":true,"channel":{"alternatives":[{"transcript":"hello"}]}}"#)
        while !transport.canReceive { await Task.yield() }
        transport.emit(#"{"type":"Metadata"}"#)
        let result = try await completion.value
        XCTAssertEqual(result, "hello")
    }

    func testStreamingTimeoutDoesNotReportSuccess() async throws {
        let stream = DeepgramStream(config: .init(apiKey: "fixture", model: "nova-3", language: "en"), finishTimeout: 0.02, makeTransport: { _ in FakeTransport() })
        try stream.connect()
        do { _ = try await stream.finish(); XCTFail("Timeout was reported as success") }
        catch { XCTAssertTrue(error.localizedDescription.contains("timed out")) }
    }

    func testWhisperRejectsInferenceAfterShutdown() async {
        let engine = WhisperEngine()
        engine.shutdownAndWait()
        do {
            _ = try await engine.transcribe(samples: Array(repeating: 0.1, count: 5000), modelPath: "/no-model-needed", language: "en")
            XCTFail("Inference accepted after shutdown")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testPartialPCMChunkIsFlushedExactlyOnce() {
        var chunks = PCMChunkBuffer()
        XCTAssertNil(chunks.append([Float](repeating: 0.1, count: 1600)))
        XCTAssertEqual(chunks.flush()?.count, 3200)
        XCTAssertNil(chunks.flush())
    }

    @MainActor
    func testPasteboardRestoresMultipleItemsAndRepresentations() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem()
        first.setString("formatted", forType: .string)
        let rtf = Data("{\\rtf1\\ansi formatted}".utf8)
        first.setData(rtf, forType: .rtf)
        let second = NSPasteboardItem()
        let png = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/AppIcon.png"))
        second.setData(png, forType: .png)
        XCTAssertTrue(board.writeObjects([first, second]))
        let snapshot = try PasteboardSnapshot(pasteboard: board)
        board.clearContents()
        board.setString("dictation", forType: .string)
        XCTAssertTrue(snapshot.restore(to: board, ifUnchanged: board.changeCount))
        XCTAssertEqual(board.pasteboardItems?.count, 2)
        XCTAssertEqual(board.pasteboardItems?[0].data(forType: .rtf), rtf)
        XCTAssertEqual(board.pasteboardItems?[1].data(forType: .png), png)
    }

    @MainActor
    func testClipboardRestoreNeverOverwritesNewUserCopy() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let snapshot = try PasteboardSnapshot(pasteboard: board)
        board.clearContents(); board.setString("dictation", forType: .string)
        let count = board.changeCount
        board.clearContents(); board.setString("new user copy", forType: .string)
        XCTAssertFalse(snapshot.restore(to: board, ifUnchanged: count))
        XCTAssertEqual(board.string(forType: .string), "new user copy")
    }

    @MainActor
    func testClipboardOwnerPreservesOriginalAcrossOverlappingPastesAndQuit() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let owner = ClipboardRestoration()
        board.setString("user original", forType: .string)
        let first = try owner.snapshotBeforeReplacing(pasteboard: board)
        board.clearContents(); board.setString("first dictation", forType: .string)
        owner.hold(first, pasteboard: board, changeCount: board.changeCount)
        let second = try owner.snapshotBeforeReplacing(pasteboard: board)
        board.clearContents(); board.setString("second dictation", forType: .string)
        owner.hold(second, pasteboard: board, changeCount: board.changeCount)
        owner.restorePending()
        XCTAssertEqual(board.string(forType: .string), "user original")
    }

    func testFailedKeychainUpdatePreservesPreviousItem() {
        let client = FakeKeychain()
        client.updateStatus = errSecInteractionNotAllowed
        XCTAssertThrowsError(try KeychainStore.set("new", forKey: "fixture", client: client))
        XCTAssertEqual(client.deleteCount, 0)
        XCTAssertEqual(client.addCount, 0)
    }

    @MainActor
    func testShortcutConflictIsReported() {
        let manager = HotkeyManager(registerKey: { _, _, _ in OSStatus(eventHotKeyExistsErr) }, installHandler: false)
        let failures = manager.register(toggle: .toggleDefault, pushToTalk: nil)
        XCTAssertEqual(failures.count, 1)
        XCTAssertTrue(failures[0].contains("Choose a different shortcut"))
    }

    @MainActor
    func testHTTPErrorCannotBecomeDownloadedModel() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HTTPErrorProtocol.self]
        let store = ModelStore(directory: directory, configuration: configuration)
        store.download(store.catalog[0])
        while store.rows[0].isDownloading { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertFalse(store.rows[0].isDownloaded)
        XCTAssertNotNil(store.rows[0].error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.path(for: store.catalog[0]).path))
    }
}

@MainActor private final class PendingPermission {
    var continuation: CheckedContinuation<Bool, Never>?
    func request() async -> Bool { await withCheckedContinuation { continuation = $0 } }
    func resolve(_ granted: Bool) { continuation?.resume(returning: granted); continuation = nil }
}

private final class FakeRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    var startCount = 0
    func start() throws { startCount += 1 }
    func stop() -> AudioRecorder.Recording { .init(samples: [], duration: 0) }
    func cancel() {}
}

private final class FakeTransport: DeepgramTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [URLSessionWebSocketTask.Message] = []
    private var receiver: (@Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void)?
    var sentClose: Bool { lock.withLock { messages.contains { if case .string(let s) = $0 { return s.contains("CloseStream") }; return false } } }
    var canReceive: Bool { lock.withLock { receiver != nil } }
    var audio: [Data] { lock.withLock { messages.compactMap { if case .data(let d) = $0 { return d }; return nil } } }
    func resume() {}
    func cancel() {}
    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void) {
        lock.withLock { messages.append(message) }; completion(nil)
    }
    func receive(completion: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void) { lock.withLock { receiver = completion } }
    func emit(_ json: String) {
        let callback = lock.withLock { let c = receiver; receiver = nil; return c }
        callback?(.success(.string(json)))
    }
}

private final class FakeKeychain: KeychainClient, @unchecked Sendable {
    var updateStatus = errSecSuccess
    var deleteCount = 0
    var addCount = 0
    func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus { updateStatus }
    func add(_ attributes: CFDictionary) -> OSStatus { addCount += 1; return errSecSuccess }
    func delete(_ query: CFDictionary) -> OSStatus { deleteCount += 1; return errSecSuccess }
    func copy(_ query: CFDictionary, result: UnsafeMutablePointer<CFTypeRef?>) -> OSStatus { errSecItemNotFound }
}

private final class HTTPErrorProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data = Data("404 model not found".utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": String(data.count)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
