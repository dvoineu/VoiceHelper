import ApplicationServices
import XCTest
@testable import Frazia

final class VoiceCommandsTests: XCTestCase {
    private func check(_ input: String, _ expected: String, submit: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let result = VoiceCommands.apply(input)
        XCTAssertEqual(result.text, expected, input, file: file, line: line)
        XCTAssertEqual(result.submit, submit, "submit for: \(input)", file: file, line: line)
    }

    func testLineBreaks() {
        check("Встреча во вторник. Новая строка. Дима, привет.", "Встреча во вторник.\nДима, привет.")
        check("Встреча во вторник. новая строка. Дима", "Встреча во вторник.\nДима")
        check("Встреча во вторник. НОВАЯ СТРОКА! Дима", "Встреча во вторник.\nДима")
        check("Первый пункт, новая строка, второй пункт.", "Первый пункт,\nвторой пункт.")
        check("Итоги. Новый абзац. Дальше текст.", "Итоги.\n\nДальше текст.")
        check("Итоги. Новый   абзац. Дальше", "Итоги.\n\nДальше")
        check("Hello. New line. World.", "Hello.\nWorld.")
        check("Hello. NEW LINE, world", "Hello.\nworld")
        check("Hello. New paragraph. World.", "Hello.\n\nWorld.")
        check("Hello! New paragraph? World", "Hello!\n\nWorld")
        check("Конец мысли… Новая строка… Новая", "Конец мысли…\nНовая")
        check("A. New line. New line. B.", "A.\n\nB.")
    }

    func testCommandsAtTheStartAndEnd() {
        check("Новая строка. Текст после.", "\nТекст после.")
        check("New paragraph. Text.", "\n\nText.")
        check("Текст. Новая строка.", "Текст.\n")
        check("Text. New paragraph", "Text.\n\n")
    }

    func testSendAtTheEnd() {
        check("Буду через пять минут. Отправь.", "Буду через пять минут.", submit: true)
        check("Готово. ОТПРАВЬ!", "Готово.", submit: true)
        check("See you soon. Send it.", "See you soon.", submit: true)
        check("Hello. New line. World. Send it.", "Hello.\nWorld.", submit: true)
        check("Привет. Новая строка. Как дела? Отправь", "Привет.\nКак дела?", submit: true)
    }

    func testNoFalsePositives() {
        for phrase in ["Готово. Отправить?", "Пожалуйста, отправь.", "Мне сказали: отправить.",
                       "Буду через пять минут, отправь.", "See you soon, send it", "Ready. Send it?"] {
            check(phrase, phrase)
        }
        check("Добавь новую строку в таблицу.", "Добавь новую строку в таблицу.")
        check("Это новая строка в таблице.", "Это новая строка в таблице.")
        check("Начнём новый абзац с цитаты.", "Начнём новый абзац с цитаты.")
        check("Please add a new line to the table.", "Please add a new line to the table.")
        check("We need a new paragraph here.", "We need a new paragraph here.")
        check("Line one new line line two", "Line one new line line two")
        check("Отправь письмо Диме.", "Отправь письмо Диме.")
        check("Я сказал отправить.", "Я сказал отправить.")
        check("Send it to me. Thanks.", "Send it to me. Thanks.")
        check("Please. Send it. Thanks.", "Please. Send it. Thanks.")
        check("Отправь. Потом позвони.", "Отправь. Потом позвони.")
        check("Send it now.", "Send it now.")
        check("Обычный текст без команд.", "Обычный текст без команд.")
    }

    func testCommandAloneIsKeptAsText() {
        check("Отправь.", "Отправь.")
        check("Send it", "Send it")
        check("Новая строка.", "Новая строка.")
        check("", "")
    }

    @MainActor
    func testCommandListIsShownInSettings() {
        XCTAssertEqual(VoiceCommands.all.count, 3)
        XCTAssertTrue(VoiceCommands.all.allSatisfy { !$0.phrases.isEmpty && !$0.title.isEmpty && !$0.resultSymbol.isEmpty })
        let first = VoiceCommands.all[0]
        XCTAssertEqual(first.phrases(for: "ru"), ["новая строка"])
        XCTAssertEqual(first.phrases(for: "en"), ["new line"])
        XCTAssertEqual(first.phrases(for: "auto"), ["новая строка", "new line"])
        XCTAssertTrue(TextInjector.Method.allCases.allSatisfy { !$0.caption.isEmpty })
    }

    @MainActor
    private func makeState(text: String, outcome: InsertionOutcome, commands: Bool = true,
                           inserted: @escaping (String) -> Void, returns: @escaping (pid_t) -> Void) -> AppState {
        let element = AXUIElementCreateApplication(31)
        var caret = 0
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in text }, insertText: { value, _, _, _, _ in
                inserted(value); caret += value.utf16.count; return outcome
            }, captureInsertionTarget: {
                .target(.init(pid: 31, bundleID: "test.chat", element: element, window: nil,
                    selection: NSRange(location: caret, length: 0), editable: true, secure: false, axWritable: true))
            }, sessionStore: temporaryStore(),
            modifierFlags: { [] }, pressReturn: { returns($0); return true })
        state.insertionReliability = .strict
        state.voiceCommandsEnabled = commands
        return state
    }

    @MainActor
    func testEnablingCommandsMidRecordingOnlyAppliesToNextSession() async {
        var texts: [String] = []
        var returns: [pid_t] = []
        let state = makeState(text: "Ready. Send it.", outcome: .inserted, commands: false,
                              inserted: { texts.append($0) }, returns: { returns.append($0) })
        defer { state.shutdown() }
        state.startDictation()
        await state.waitForStartup()
        state.voiceCommandsEnabled = true
        state.finishDictation()
        await state.waitForCompletion()
        XCTAssertEqual(texts, ["Ready. Send it."])
        XCTAssertTrue(returns.isEmpty)
        await runDictation(state)
        XCTAssertEqual(texts.last, "Ready.")
        XCTAssertEqual(returns, [31])
    }

    @MainActor
    func testSendCommandPressesReturnOnceAfterInsertion() async {
        var texts: [String] = []
        var pids: [pid_t] = []
        let state = makeState(text: "Буду через пять минут. Отправь.", outcome: .inserted,
                              inserted: { texts.append($0) }, returns: { pids.append($0) })
        await runDictation(state)
        XCTAssertEqual(texts, ["Буду через пять минут."])
        XCTAssertEqual(pids, [31])
        XCTAssertEqual(state.hudResult, .inserted(words: 4, submitted: true))
        state.shutdown()
    }

    @MainActor
    func testCleanupCannotCreateSendCommand() async {
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "Пожалуйста, отправь." }, processText: { _ in "Пожалуйста. Отправь." },
            insertText: { text, _, _, _, _ in
                XCTAssertEqual(text, "Пожалуйста. Отправь.")
                return .inserted
            }, sessionStore: temporaryStore(), pressReturn: { _ in XCTFail("Return"); return true })
        await runDictation(state)
        XCTAssertEqual(state.dictations.latest?.bestText, "Пожалуйста. Отправь.")
        state.shutdown()
    }

    @MainActor
    func testSendCommandDoesNotPressReturnWhenInsertionFails() async {
        var pids: [pid_t] = []
        let state = makeState(text: "Готово. Отправь.", outcome: .failed(.focusChanged),
                              inserted: { _ in }, returns: { pids.append($0) })
        await runDictation(state)
        XCTAssertEqual(pids, [])
        state.shutdown()
    }

    @MainActor
    func testTurningCommandsOffKeepsTheText() async {
        var texts: [String] = []
        var pids: [pid_t] = []
        let state = makeState(text: "Итоги. Новая строка. Отправь.", outcome: .inserted, commands: false,
                              inserted: { texts.append($0) }, returns: { pids.append($0) })
        await runDictation(state)
        XCTAssertEqual(texts, ["Итоги. Новая строка. Отправь."])
        XCTAssertEqual(pids, [])
        state.shutdown()
    }

    @MainActor
    func testHistoryKeepsRecognizedAndFinalText() async throws {
        let store = temporaryStore()
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "Итоги. Новый абзац. Дальше." }, insertText: { _, _, _, _, _ in .inserted },
            sessionStore: store)
        await runDictation(state)
        let records = try await store.list()
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.rawText, "Итоги. Новый абзац. Дальше.")
        XCTAssertEqual(record.text, "Итоги.\n\nДальше.")
        state.shutdown()
    }
}
