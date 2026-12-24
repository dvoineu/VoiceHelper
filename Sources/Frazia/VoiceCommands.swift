import Foundation

/// Spoken formatting commands, applied to the final recognized text before
/// insertion. A command counts only as a phrase of its own, set off by
/// punctuation or the text's ends: "Tuesday. New line. Dima" breaks the
/// line, "add a new line to the table" does not. A dictionary, no model.
enum VoiceCommands {
    struct Command: Identifiable, Sendable {
        let phrases: [String]
        let title: String
        let resultSymbol: String
        var id: String { phrases[0] }

        func phrases(for languageCode: String) -> [String] {
            switch languageCode {
            case "en":
                let ascii = phrases.filter { $0.allSatisfy(\.isASCII) }
                return ascii.isEmpty ? phrases : ascii
            case "auto":
                return phrases
            default:
                let nonAscii = phrases.filter { !$0.allSatisfy(\.isASCII) }
                return nonAscii.isEmpty ? phrases : nonAscii
            }
        }
    }

    static let newLine = ["новая строка", "new line"]
    static let newParagraph = ["новый абзац", "new paragraph"]
    /// Only at the very end of a dictation.
    static let send = ["отправь", "отправить", "send it"]

    static var all: [Command] {
        [
            .init(phrases: newLine, title: String(localized: "Line break"), resultSymbol: "↵"),
            .init(phrases: newParagraph, title: String(localized: "New paragraph"), resultSymbol: "↵↵"),
            .init(phrases: send, title: String(localized: "At the end: insert and press Return"), resultSymbol: String(localized: "insert and ↩")),
        ]
    }

    private static let delimiters: Set<Character> = [".", ",", "!", "?", ";", ":", "…", "\n"]

    static func normalize(_ phrase: Substring) -> String {
        phrase.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    /// Splits text into phrases, each followed by its run of delimiters.
    private static func pieces(_ text: String) -> [(content: Substring, delimiters: Substring)] {
        var result: [(Substring, Substring)] = []
        var index = text.startIndex
        while index < text.endIndex {
            let contentEnd = text[index...].firstIndex(where: delimiters.contains) ?? text.endIndex
            let delimiterEnd = text[contentEnd...].firstIndex(where: { !delimiters.contains($0) }) ?? text.endIndex
            result.append((text[index..<contentEnd], text[contentEnd..<delimiterEnd]))
            index = delimiterEnd
        }
        return result
    }

    static func apply(_ text: String, allowSubmit: Bool = true) -> (text: String, submit: Bool) {
        var parts = pieces(text)
        var submit = false
        // A request inside a sentence or a question is literal dictation.
        // Formatting commands still allow commas and other short pauses.
        if allowSubmit, let lastIndex = parts.lastIndex(where: { !normalize($0.content).isEmpty }),
           lastIndex > 0, send.contains(normalize(parts[lastIndex].content)),
           parts[lastIndex - 1].delimiters.contains(where: { ".!?…\n".contains($0) }),
           !parts[lastIndex].delimiters.contains("?") {
            parts.removeSubrange(lastIndex...)
            submit = true
        }
        var output = ""
        var lineStart = false
        for part in parts {
            let phrase = normalize(part.content)
            let breakText = newLine.contains(phrase) ? "\n" : newParagraph.contains(phrase) ? "\n\n" : nil
            if let breakText {
                while output.last == " " || output.last == "\t" { output.removeLast() }
                output += breakText
                lineStart = true
                continue
            }
            var content = part.content
            if lineStart {
                content = content.drop(while: { $0 == " " || $0 == "\t" })
                if content.isEmpty && part.delimiters.isEmpty { continue }
            }
            output += content
            output += part.delimiters
            lineStart = part.delimiters.last == "\n"
        }
        if submit {
            while let last = output.last, last.isWhitespace || [",", ";", ":", "—", "-"].contains(last) { output.removeLast() }
        }
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (text, false) }
        return (output, submit)
    }
}
