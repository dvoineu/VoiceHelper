import XCTest
@testable import VoiceHelper

final class HistoryTests: XCTestCase {
    func testMemoryOnlyHistoryKeepsTheNewestFifty() async throws {
        let clock = FixtureClock()
        let store = SessionStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("vh-history-\(UUID())"),
                                 now: { clock.now }, memoryRecordLimit: 50)
        var ids: [UUID] = []
        for index in 0..<53 {
            clock.now = Date(timeIntervalSince1970: 1_000 + Double(index))
            let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
            await store.release(row.id)
            ids.append(row.id)
        }
        let rows = try await store.list()
        XCTAssertEqual(rows.count, 50)
        XCTAssertEqual(rows.first?.id, ids.last)
        XCTAssertFalse(rows.contains { ids.prefix(3).contains($0.id) })
    }

    func testOldRecordsWithoutAppDecode() throws {
        let json = #"{"schemaVersion":2,"id":"\#(UUID().uuidString)","createdAt":0,"config":{"provider":"local","model":"tiny","language":"en","endpointWasRedacted":false},"status":"ready","text":"hi"}"#
        let row = try JSONDecoder().decode(SavedDictation.self, from: Data(json.utf8))
        XCTAssertNil(row.targetApp); XCTAssertEqual(row.repeatPastes, 0); XCTAssertEqual(row.bestText, "hi")
        var updated = row; updated.targetApp = TargetApp(name: "Notes", bundleID: "com.apple.Notes")
        let round = try JSONDecoder().decode(SavedDictation.self, from: JSONEncoder().encode(updated))
        XCTAssertEqual(round.targetApp?.name, "Notes")
    }

    func testSearchIgnoresCaseAndYo() {
        var row = savedRecord("Ёлка в офисе. Release on Tuesday", at: 0)
        row.targetApp = TargetApp(name: "Telegram", bundleID: nil)
        for query in ["елка", "ЁЛКА", "release", "TUESDAY", "telegram", "  ", ""] {
            XCTAssertTrue(HistorySearch.matches(row, query: query), query)
        }
        for query in ["ёжик", "friday", "елки"] { XCTAssertFalse(HistorySearch.matches(row, query: query), query) }
        let empty = savedRecord(nil, at: 0)
        XCTAssertFalse(HistorySearch.matches(empty, query: "a"))
    }

    func testHistoryStatusFromInsertionAndRecognition() {
        var row = savedRecord("x", at: 0)
        row.status = .ready
        XCTAssertEqual(row.historyStatus, .ready)
        row.insertionCode = "inserted"; XCTAssertEqual(row.historyStatus, .inserted)
        row.insertionCode = "attemptedUnverified"; XCTAssertEqual(row.historyStatus, .unconfirmed)
        row.insertionCode = "requiresManualCopy"; XCTAssertEqual(row.historyStatus, .notInserted)
        row.insertionCode = nil; row.status = .failed; XCTAssertEqual(row.historyStatus, .failed)
        row.status = .interrupted; XCTAssertEqual(row.historyStatus, .interrupted)
    }

    func testHistoryFiltersMatchAndCountStatuses() {
        var inserted = savedRecord("one", at: 100)
        inserted.insertionCode = "inserted"

        var notInserted = savedRecord("two", at: 200)
        notInserted.insertionCode = "requiresManualCopy"

        var failed = savedRecord(nil, at: 300)
        failed.status = .failed

        var interrupted = savedRecord("four", at: 400)
        interrupted.status = .interrupted

        let records = [inserted, notInserted, failed, interrupted]
        XCTAssertEqual(HistoryFilter.all.count(in: records), 4)
        XCTAssertEqual(HistoryFilter.notInserted.count(in: records), 1)
        XCTAssertEqual(HistoryFilter.failed.count(in: records), 2)
        XCTAssertTrue(HistoryFilter.notInserted.chipTitle(in: records).contains("1"))
        XCTAssertTrue(HistoryFilter.failed.chipTitle(in: records).contains("2"))
    }

    func testDayGroupingLabelsTodayYesterdayAndDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_715_000_000) // 2024-05-06
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        let olderThisYear = calendar.date(byAdding: .day, value: -5, to: now)!
        let previousYear = calendar.date(byAdding: .year, value: -1, to: now)!

        XCTAssertEqual(HistoryDayGrouping.dayTitle(for: now, now: now, calendar: calendar), "Today")
        XCTAssertEqual(HistoryDayGrouping.dayTitle(for: yesterday, now: now, calendar: calendar), "Yesterday")
        let olderTitle = HistoryDayGrouping.dayTitle(for: olderThisYear, now: now, calendar: calendar)
        XCTAssertFalse(olderTitle.contains("2024"))
        let prevYearTitle = HistoryDayGrouping.dayTitle(for: previousYear, now: now, calendar: calendar)
        XCTAssertTrue(prevYearTitle.contains("2023"))
    }
}

private final class FixtureClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_000)
    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
