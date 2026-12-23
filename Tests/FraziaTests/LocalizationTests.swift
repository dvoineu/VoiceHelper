import Foundation
import XCTest
@testable import Frazia

final class LocalizationTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadCatalog(named name: String) throws -> [String: Any] {
        let url = repoRoot.appendingPathComponent("Sources/Frazia/Resources/\(name).xcstrings")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func localizationBundle(for language: String) throws -> Bundle {
        let path = try XCTUnwrap(Bundle.module.path(forResource: language, ofType: "lproj"))
        return try XCTUnwrap(Bundle(path: path))
    }

    func testAllLocalizedStringsInSourceAreTranslatedInCatalog() throws {
        let catalog = try loadCatalog(named: "Localizable")
        let strings = try XCTUnwrap(catalog["strings"] as? [String: Any])
        let sourcesDir = repoRoot.appendingPathComponent("Sources/Frazia")
        let files = try FileManager.default.contentsOfDirectory(at: sourcesDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }

        var extractedKeys = Set<String>()
        for file in files {
            let content = try String(contentsOf: file, encoding: .utf8)
            for key in Self.extractLocalizedKeys(from: content, fileName: file.lastPathComponent) {
                extractedKeys.insert(key)
            }
        }

        XCTAssertGreaterThan(extractedKeys.count, 400)
        for key in extractedKeys.sorted() {
            guard let entry = strings[key] as? [String: Any],
                  let localizations = entry["localizations"] as? [String: Any] else {
                XCTFail("Missing catalog entry for key: \(key)")
                continue
            }
            for locale in ["en", "ru"] {
                guard let localeEntry = localizations[locale] as? [String: Any] else {
                    XCTFail("Missing '\(locale)' localization for key: \(key)")
                    continue
                }
                if let unit = localeEntry["stringUnit"] as? [String: Any] {
                    let value = unit["value"] as? String ?? ""
                    XCTAssertFalse(value.isEmpty, "Empty '\(locale)' translation for key: \(key)")
                } else if let variations = localeEntry["variations"] as? [String: Any],
                          let plural = variations["plural"] as? [String: Any] {
                    let requiredCategories = locale == "ru" ? ["one", "few", "many", "other"] : ["one", "other"]
                    for category in requiredCategories {
                        let catDict = plural[category] as? [String: Any]
                        let unit = catDict?["stringUnit"] as? [String: Any]
                        let value = unit?["value"] as? String ?? ""
                        XCTAssertFalse(value.isEmpty, "Empty '\(locale)' plural '\(category)' for key: \(key)")
                    }
                } else {
                    XCTFail("Malformed '\(locale)' entry for key: \(key)")
                }
            }
        }
    }

    func testRussianBundleResolvesGlossaryAndPluralRules() throws {
        let ruBundle = try localizationBundle(for: "ru")
        let enBundle = try localizationBundle(for: "en")
        let ruLocale = Locale(identifier: "ru")
        let enLocale = Locale(identifier: "en")

        // Sidebar sections
        XCTAssertEqual(String(localized: "General", bundle: ruBundle, locale: ruLocale), "Основное")
        XCTAssertEqual(String(localized: "Microphone", bundle: ruBundle, locale: ruLocale), "Микрофон")
        XCTAssertEqual(String(localized: "Recognition", bundle: ruBundle, locale: ruLocale), "Распознавание")
        XCTAssertEqual(String(localized: "Insertion", bundle: ruBundle, locale: ruLocale), "Вставка")
        XCTAssertEqual(String(localized: "Apps", bundle: ruBundle, locale: ruLocale), "Приложения")
        XCTAssertEqual(String(localized: "Dictionary", bundle: ruBundle, locale: ruLocale), "Словарь")
        XCTAssertEqual(String(localized: "Dictations", bundle: ruBundle, locale: ruLocale), "Диктовки")
        XCTAssertEqual(String(localized: "Shortcuts", bundle: ruBundle, locale: ruLocale), "Клавиши")

        // Menu & actions
        XCTAssertEqual(String(localized: "Start Dictation", bundle: ruBundle, locale: ruLocale), "Начать диктовку")
        XCTAssertEqual(String(localized: "Stop Dictation", bundle: ruBundle, locale: ruLocale), "Остановить диктовку")
        XCTAssertEqual(String(localized: "Cancel Dictation", bundle: ruBundle, locale: ruLocale), "Отменить диктовку")
        XCTAssertEqual(String(localized: "Paste Last Dictation", bundle: ruBundle, locale: ruLocale), "Вставить последнюю диктовку")
        XCTAssertEqual(String(localized: "Copy Last Dictation", bundle: ruBundle, locale: ruLocale), "Скопировать последнюю диктовку")
        XCTAssertEqual(String(localized: "All Dictations…", bundle: ruBundle, locale: ruLocale), "Все диктовки…")
        XCTAssertEqual(String(localized: "Repeat Initial Setup…", bundle: ruBundle, locale: ruLocale), "Повторить первичную настройку…")
        XCTAssertEqual(String(localized: "Recognize Again", bundle: ruBundle, locale: ruLocale), "Распознать заново")

        // Canonical scenario names
        XCTAssertEqual(String(localized: "Quick Replies", bundle: ruBundle, locale: ruLocale), "Быстрые ответы")
        XCTAssertEqual(String(localized: "Everyday Text", bundle: ruBundle, locale: ruLocale), "Повседневный текст")
        XCTAssertEqual(String(localized: "Emails & Docs", bundle: ruBundle, locale: ruLocale), "Письма и документы")
        XCTAssertEqual(String(localized: "Terms & Numbers", bundle: ruBundle, locale: ruLocale), "Термины и цифры")

        // Russian pluralization (one / few / many)
        XCTAssertEqual(String(localized: "Inserted · \(1) words", bundle: ruBundle, locale: ruLocale), "Вставлено · 1 слово")
        XCTAssertEqual(String(localized: "Inserted · \(2) words", bundle: ruBundle, locale: ruLocale), "Вставлено · 2 слова")
        XCTAssertEqual(String(localized: "Inserted · \(5) words", bundle: ruBundle, locale: ruLocale), "Вставлено · 5 слов")
        XCTAssertEqual(String(localized: "Inserted · \(21) words", bundle: ruBundle, locale: ruLocale), "Вставлено · 21 слово")

        XCTAssertEqual(String(localized: "Pasted again \(1) times", bundle: ruBundle, locale: ruLocale), "Вставлено повторно 1 раз")
        XCTAssertEqual(String(localized: "Pasted again \(3) times", bundle: ruBundle, locale: ruLocale), "Вставлено повторно 3 раза")
        XCTAssertEqual(String(localized: "Pasted again \(5) times", bundle: ruBundle, locale: ruLocale), "Вставлено повторно 5 раз")

        // English pluralization
        XCTAssertEqual(String(localized: "Inserted · \(1) words", bundle: enBundle, locale: enLocale), "Inserted · 1 word")
        XCTAssertEqual(String(localized: "Inserted · \(2) words", bundle: enBundle, locale: enLocale), "Inserted · 2 words")
    }

    func testInfoPlistSupportsEnglishAndRussian() throws {
        let plistURL = repoRoot.appendingPathComponent("Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let localizations = try XCTUnwrap(plist["CFBundleLocalizations"] as? [String])
        XCTAssertEqual(Set(localizations), Set(["en", "ru"]))

        let ruBundle = try localizationBundle(for: "ru")
        let usage = ruBundle.localizedString(forKey: "NSMicrophoneUsageDescription", value: nil, table: "InfoPlist")
        XCTAssertTrue(usage.contains("Frazia"), "Unexpected InfoPlist translation: \(usage)")
        XCTAssertTrue(usage.contains("речь"), "Expected Russian microphone usage description, got: \(usage)")
    }

    private static func extractLocalizedKeys(from text: String, fileName: String) -> [String] {
        var results: [String] = []
        let needle = "String(localized: \""
        var searchStart = text.startIndex
        while let range = text.range(of: needle, range: searchStart..<text.endIndex) {
            var index = range.upperBound
            var chars = ""
            while index < text.endIndex {
                let ch = text[index]
                if ch == "\\" {
                    let next = text.index(after: index)
                    if next < text.endIndex && text[next] == "(" {
                        var cursor = text.index(after: next)
                        var depth = 1
                        var expr = ""
                        while cursor < text.endIndex && depth > 0 {
                            let c = text[cursor]
                            if c == "(" { depth += 1 }
                            else if c == ")" {
                                depth -= 1
                                if depth == 0 { break }
                            }
                            expr.append(c)
                            cursor = text.index(after: cursor)
                        }
                        for inner in extractLocalizedKeys(from: expr, fileName: fileName) {
                            results.append(inner)
                        }
                        if expr.contains("specifier: \"%.1f\"") {
                            chars += "%.1f"
                        } else if ["count", "words", "record.repeatPastes", "remainingHours",
                                   "AppState.wordCount(text)", "models.totalDownloadedMB",
                                   "row.model.sizeMB", "hardware.memoryGB"].contains(expr) || expr.contains("rounded()") {
                            chars += "%lld"
                        } else if expr == "code" && fileName == "WhisperLocalTranscriber.swift" && chars.contains("Local transcription failed") {
                            chars += "%d"
                        } else if expr == "code" {
                            chars += "%lld"
                        } else if expr == "status" {
                            chars += "%d"
                        } else {
                            chars += "%@"
                        }
                        index = cursor < text.endIndex ? text.index(after: cursor) : text.endIndex
                        continue
                    } else if next < text.endIndex {
                        chars.append(ch)
                        chars.append(text[next])
                        index = text.index(after: next)
                        continue
                    }
                } else if ch == "\"" {
                    break
                }
                chars.append(ch)
                index = text.index(after: index)
            }
            results.append(chars)
            searchStart = index < text.endIndex ? text.index(after: index) : text.endIndex
        }
        return results
    }
}
