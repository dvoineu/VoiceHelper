#if FRAZIA_DEV_BENCHMARK
import Foundation

// MARK: - Objective Scoring & Word-Level Diff (Dev-Only)

enum BenchmarkDiffSegment: Codable, Equatable, Sendable {
    case equal(String)
    case delete(String)
    case insert(String)
    case replace(expected: String, actual: String)
}

struct BenchmarkScore: Codable, Equatable, Sendable {
    let normalizedWER: Double
    let exactWER: Double
    let wordCountReference: Int
    let wordCountHypothesis: Int
    let matchedTerms: [String]
    let missedTerms: [String]
    let diff: [BenchmarkDiffSegment]

    var termHitRate: Double? {
        let total = matchedTerms.count + missedTerms.count
        guard total > 0 else { return nil }
        return Double(matchedTerms.count) / Double(total)
    }
}

enum BenchmarkScorer {
    static func score(reference: String, hypothesis: String, keyTerms: [String] = []) -> BenchmarkScore {
        let refNorm = normalizeTokens(reference)
        let hypNorm = normalizeTokens(hypothesis)
        let normWER = editDistance(refNorm, hypNorm) / Double(max(1, refNorm.count))

        let refExact = exactTokens(reference)
        let hypExact = exactTokens(hypothesis)
        let exactWER = editDistance(refExact, hypExact) / Double(max(1, refExact.count))

        let diff = wordDiff(reference: refExact, hypothesis: hypExact)

        var matched: [String] = []
        var missed: [String] = []
        let refLower = reference.lowercased()
        let hypLower = hypothesis.lowercased()
        for term in keyTerms {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let termLower = trimmed.lowercased()
            // Only score terms that actually occur in this sample's reference text.
            if !refLower.isEmpty && !refLower.contains(termLower) { continue }
            if hypLower.contains(termLower) {
                matched.append(trimmed)
            } else {
                missed.append(trimmed)
            }
        }

        return BenchmarkScore(
            normalizedWER: normWER,
            exactWER: exactWER,
            wordCountReference: refNorm.count,
            wordCountHypothesis: hypNorm.count,
            matchedTerms: matched,
            missedTerms: missed,
            diff: diff
        )
    }

    static func normalizeTokens(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    static func exactTokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace })
            .map { String($0) }
    }

    static func editDistance(_ a: [String], _ b: [String]) -> Double {
        let m = a.count
        let n = b.count
        if m == 0 { return Double(n) }
        if n == 0 { return Double(m) }
        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return Double(prev[n])
    }

    static func wordDiff(reference a: [String], hypothesis b: [String]) -> [BenchmarkDiffSegment] {
        let m = a.count
        let n = b.count
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0...m { dp[i][0] = i }
        for j in 0...n { dp[0][j] = j }
        for i in 1...m {
            for j in 1...n {
                let same = canonicalMatch(a[i - 1], b[j - 1])
                dp[i][j] = min(
                    dp[i - 1][j] + 1,
                    dp[i][j - 1] + 1,
                    dp[i - 1][j - 1] + (same ? 0 : 1)
                )
            }
        }
        var rev: [BenchmarkDiffSegment] = []
        var i = m
        var j = n
        while i > 0 || j > 0 {
            if i > 0 && j > 0 && canonicalMatch(a[i - 1], b[j - 1]) && dp[i][j] == dp[i - 1][j - 1] {
                rev.append(.equal(b[j - 1]))
                i -= 1; j -= 1
            } else if i > 0 && j > 0 && dp[i][j] == dp[i - 1][j - 1] + 1 {
                rev.append(.replace(expected: a[i - 1], actual: b[j - 1]))
                i -= 1; j -= 1
            } else if i > 0 && dp[i][j] == dp[i - 1][j] + 1 {
                rev.append(.delete(a[i - 1]))
                i -= 1
            } else {
                rev.append(.insert(b[j - 1]))
                j -= 1
            }
        }
        return rev.reversed()
    }

    private static func canonicalMatch(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        let l = lhs.trimmingCharacters(in: .punctuationCharacters).lowercased().replacingOccurrences(of: "ё", with: "е")
        let r = rhs.trimmingCharacters(in: .punctuationCharacters).lowercased().replacingOccurrences(of: "ё", with: "е")
        return !l.isEmpty && l == r && lhs == rhs
    }
}

// MARK: - Benchmark Report Model & Writers

struct BenchmarkEntry: Codable, Sendable, Identifiable {
    let id: String
    let sampleName: String
    let audioSeconds: Double
    let label: String
    let primaryModelID: String
    let primaryModelName: String
    let primaryEngine: String
    let secondaryModelID: String?
    let secondaryModelName: String?
    let cleanupModelID: String?
    let cleanupModelName: String?
    let cleanupMode: String
    let language: String
    let usedCustomWords: Bool
    let usedVADChunking: Bool
    let rawText: String
    let secondaryText: String?
    let finalText: String
    let asrSeconds: Double
    let cleanupSeconds: Double
    let totalSeconds: Double
    let error: String?
    let score: BenchmarkScore?
}

struct BenchmarkReport: Codable, Sendable {
    let generatedAtISO: String
    let machineChip: String
    let memoryGB: Int
    let customWords: String
    let references: [String: String]
    let entries: [BenchmarkEntry]
}

enum BenchmarkStorage {
    static var devRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoiceHelper-Dev", isDirectory: true)
    }

    static var clipsDirectory: URL {
        devRoot.appendingPathComponent("BenchmarkClips", isDirectory: true)
    }

    static var lastClipURL: URL {
        clipsDirectory.appendingPathComponent("last-test-clip.wav")
    }

    static var benchmarksDirectory: URL {
        devRoot.appendingPathComponent("Benchmarks", isDirectory: true)
    }

    static func newReportDirectory() -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return benchmarksDirectory.appendingPathComponent(formatter.string(from: Date()), isDirectory: true)
    }
}

enum BenchmarkReportWriter {
    static func write(_ report: BenchmarkReport, to directory: URL) throws -> (json: URL, markdown: URL, html: URL) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let jsonURL = directory.appendingPathComponent("report.json")
        let mdURL = directory.appendingPathComponent("report.md")
        let htmlURL = directory.appendingPathComponent("report.html")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: jsonURL, options: .atomic)
        try renderMarkdown(report).write(to: mdURL, atomically: true, encoding: .utf8)
        try renderHTML(report).write(to: htmlURL, atomically: true, encoding: .utf8)
        return (jsonURL, mdURL, htmlURL)
    }

    static func renderMarkdown(_ report: BenchmarkReport) -> String {
        var lines: [String] = [
            "# Frazia Local ASR Benchmark Report",
            "",
            "- **Generated:** \(report.generatedAtISO)",
            "- **Hardware:** \(report.machineChip), \(report.memoryGB) GB",
            "- **Custom words:** \(report.customWords.isEmpty ? "(none)" : report.customWords)",
            "",
            "| Sample | Pipeline | Lang | Dict | Cleanup | Norm WER | Exact WER | Terms | Time (ASR + Clean) |",
            "| :--- | :--- | :---: | :---: | :--- | :---: | :---: | :---: | :---: |",
        ]

        for entry in report.entries {
            let norm = entry.score.map { String(format: "%.1f%%", $0.normalizedWER * 100) } ?? "—"
            let exact = entry.score.map { String(format: "%.1f%%", $0.exactWER * 100) } ?? "—"
            let terms: String
            if let s = entry.score, let rate = s.termHitRate {
                terms = "\(s.matchedTerms.count)/\(s.matchedTerms.count + s.missedTerms.count) (\(Int((rate * 100).rounded()))%)"
            } else {
                terms = "—"
            }
            let timing = entry.cleanupSeconds > 0
                ? String(format: "%.2fs (%.2fs + %.2fs)", entry.totalSeconds, entry.asrSeconds, entry.cleanupSeconds)
                : String(format: "%.2fs", entry.totalSeconds)
            let dictFlag = entry.usedCustomWords ? "Yes" : "No"
            let cleanDesc = entry.cleanupModelName.map { "\($0) (\(entry.cleanupMode))" } ?? "Off"
            lines.append("| \(entry.sampleName) | \(entry.label) | `\(entry.language)` | \(dictFlag) | \(cleanDesc) | \(norm) | \(exact) | \(terms) | \(timing) |")
        }

        lines.append("")
        lines.append("## Outputs")
        for entry in report.entries {
            lines.append("")
            lines.append("### \(entry.sampleName) — \(entry.label) [\(entry.language), dict=\(entry.usedCustomWords ? "on" : "off")]")
            if let error = entry.error {
                lines.append("**ERROR:** \(error)")
            } else {
                lines.append(entry.finalText)
                if let missed = entry.score?.missedTerms, !missed.isEmpty {
                    lines.append("")
                    lines.append("- **Missed terms:** `\(missed.joined(separator: "`, `"))`")
                }
                if entry.rawText != entry.finalText {
                    lines.append("- **Raw:** \(entry.rawText)")
                }
                if let second = entry.secondaryText, !second.isEmpty {
                    lines.append("- **Second ASR:** \(second)")
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func renderHTML(_ report: BenchmarkReport) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }

        let sortedEntries = report.entries.sorted { a, b in
            if a.sampleName != b.sampleName { return a.sampleName < b.sampleName }
            let wa = a.score?.normalizedWER ?? 999
            let wb = b.score?.normalizedWER ?? 999
            if abs(wa - wb) > 0.0001 { return wa < wb }
            return a.totalSeconds < b.totalSeconds
        }

        var rowsHTML = ""
        var cardsHTML = ""

        for entry in sortedEntries {
            let normStr = entry.score.map { String(format: "%.1f%%", $0.normalizedWER * 100) } ?? "—"
            let exactStr = entry.score.map { String(format: "%.1f%%", $0.exactWER * 100) } ?? "—"
            let normVal = entry.score.map { String(format: "%.4f", $0.normalizedWER) } ?? "99"
            let exactVal = entry.score.map { String(format: "%.4f", $0.exactWER) } ?? "99"
            let termsStr: String
            if let s = entry.score, !s.matchedTerms.isEmpty || !s.missedTerms.isEmpty {
                termsStr = "\(s.matchedTerms.count)/\(s.matchedTerms.count + s.missedTerms.count)"
            } else {
                termsStr = "—"
            }
            let timingStr = entry.cleanupSeconds > 0
                ? String(format: "%.2fs <span class=\"muted\">(%.2fs + %.2fs)</span>", entry.totalSeconds, entry.asrSeconds, entry.cleanupSeconds)
                : String(format: "%.2fs", entry.totalSeconds)
            let dictStr = entry.usedCustomWords ? "On" : "Off"
            let cleanLabel = entry.cleanupModelName.map { "\($0) · \(entry.cleanupMode)" } ?? "Off"
            let werClass: String = {
                guard let w = entry.score?.normalizedWER else { return "" }
                if w <= 0.05 { return "good" }
                if w <= 0.12 { return "ok" }
                return "warn"
            }()

            let dataAttrs = """
            data-sample="\(esc(entry.sampleName))" data-lang="\(esc(entry.language))" data-dict="\(dictStr)" data-engine="\(esc(entry.primaryEngine))" data-cleanup="\(entry.cleanupModelName != nil ? "On" : "Off")" data-norm="\(normVal)" data-exact="\(exactVal)" data-time="\(String(format: "%.3f", entry.totalSeconds))"
            """

            rowsHTML += """
            <tr \(dataAttrs)>
              <td>\(esc(entry.sampleName))</td>
              <td><strong>\(esc(entry.label))</strong><br><span class="muted">\(esc(entry.primaryEngine))\(entry.usedVADChunking ? "" : " · no-VAD-chunk")</span></td>
              <td><code>\(esc(entry.language))</code></td>
              <td><span class="pill \(entry.usedCustomWords ? "pill-on" : "")">\(dictStr)</span></td>
              <td>\(esc(cleanLabel))</td>
              <td class="num \(werClass)">\(normStr)</td>
              <td class="num">\(exactStr)</td>
              <td class="num">\(termsStr)</td>
              <td class="num">\(timingStr)</td>
            </tr>
            """

            let bodyHTML: String
            if let error = entry.error {
                bodyHTML = "<div class=\"err\">Error: \(esc(error))</div>"
            } else if let diff = entry.score?.diff, !diff.isEmpty {
                let renderedDiff = diff.map { seg -> String in
                    switch seg {
                    case .equal(let w):
                        return "<span class=\"d-eq\">\(esc(w))</span>"
                    case .delete(let w):
                        return "<span class=\"d-del\" title=\"Missed\">\(esc(w))</span>"
                    case .insert(let w):
                        return "<span class=\"d-ins\" title=\"Inserted\">\(esc(w))</span>"
                    case .replace(let expected, let actual):
                        return "<span class=\"d-rep\" title=\"Expected: \(esc(expected))\"><del>\(esc(expected))</del> <ins>\(esc(actual))</ins></span>"
                    }
                }.joined(separator: " ")
                bodyHTML = "<div class=\"transcript\">\(renderedDiff)</div>"
            } else {
                bodyHTML = "<div class=\"transcript\">\(esc(entry.finalText))</div>"
            }

            var extrasHTML = ""
            if let missed = entry.score?.missedTerms, !missed.isEmpty {
                let pills = missed.map { "<span class=\"pill pill-miss\">\(esc($0))</span>" }.joined(separator: " ")
                extrasHTML += "<div class=\"meta-row\"><span class=\"muted\">Missed terms:</span> \(pills)</div>"
            }
            if entry.rawText != entry.finalText && !entry.rawText.isEmpty {
                extrasHTML += "<details><summary>Raw ASR</summary><p class=\"subtext\">\(esc(entry.rawText))</p></details>"
            }
            if let second = entry.secondaryText, !second.isEmpty {
                extrasHTML += "<details><summary>Second ASR (\(esc(entry.secondaryModelName ?? "")))</summary><p class=\"subtext\">\(esc(second))</p></details>"
            }

            cardsHTML += """
            <article class="card" \(dataAttrs)>
              <div class="card-head">
                <div>
                  <span class="badge">\(esc(entry.sampleName))</span>
                  <strong>\(esc(entry.label))</strong>
                  <span class="pill">\(esc(entry.language))</span>
                  <span class="pill \(entry.usedCustomWords ? "pill-on" : "")">Dict: \(dictStr)</span>
                </div>
                <div class="metrics">
                  <span class="metric \(werClass)">Norm WER: <strong>\(normStr)</strong></span>
                  <span class="metric">Exact: <strong>\(exactStr)</strong></span>
                  <span class="metric">Terms: <strong>\(termsStr)</strong></span>
                  <span class="metric">Time: <strong>\(timingStr)</strong></span>
                </div>
              </div>
              \(bodyHTML)
              \(extrasHTML)
            </article>
            """
        }

        let refsHTML = report.references.sorted(by: { $0.key < $1.key }).map { name, text in
            "<details open><summary>Reference: \(esc(name))</summary><p class=\"ref-text\">\(esc(text))</p></details>"
        }.joined(separator: "\n")

        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Frazia Local ASR Benchmark</title>
        <style>
          :root {
            color-scheme: light dark;
            --bg: #f6f7f9; --card: #ffffff; --fg: #181a1f; --muted: #646a73; --border: #e1e4ea;
            --good: #16794a; --ok: #9a6700; --warn: #cf222e; --accent: #0969da;
            --del-bg: rgba(207,34,46,.14); --ins-bg: rgba(9,105,218,.14); --rep-bg: rgba(154,103,0,.14);
          }
          @media (prefers-color-scheme: dark) {
            :root {
              --bg: #0f1115; --card: #171a21; --fg: #e6edf3; --muted: #8b949e; --border: #2b313c;
              --good: #3fb950; --ok: #d29922; --warn: #f85149; --accent: #58a6ff;
              --del-bg: rgba(248,81,73,.22); --ins-bg: rgba(88,166,255,.22); --rep-bg: rgba(210,153,34,.22);
            }
          }
          body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; background: var(--bg); color: var(--fg); margin: 0; padding: 24px; line-height: 1.5; }
          .wrap { max-width: 1220px; margin: 0 auto; }
          h1 { margin: 0 0 6px; font-size: 24px; }
          .muted { color: var(--muted); font-size: 13px; }
          .controls { display: flex; flex-wrap: wrap; gap: 10px; margin: 16px 0; align-items: center; }
          select, button { background: var(--card); color: var(--fg); border: 1px solid var(--border); border-radius: 8px; padding: 6px 10px; font-size: 13px; cursor: pointer; }
          table { width: 100%; border-collapse: collapse; background: var(--card); border: 1px solid var(--border); border-radius: 10px; overflow: hidden; margin-bottom: 20px; font-size: 13px; }
          th, td { padding: 9px 11px; border-bottom: 1px solid var(--border); text-align: left; vertical-align: top; }
          th { background: rgba(127,127,127,.08); font-weight: 600; cursor: pointer; user-select: none; }
          td.num, th.num { text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
          .good { color: var(--good); font-weight: 600; }
          .ok { color: var(--ok); font-weight: 600; }
          .warn { color: var(--warn); font-weight: 600; }
          .pill { display: inline-block; font-size: 11px; padding: 2px 7px; border-radius: 99px; border: 1px solid var(--border); margin-left: 4px; }
          .pill-on { border-color: var(--accent); color: var(--accent); }
          .pill-miss { border-color: var(--warn); color: var(--warn); background: var(--del-bg); }
          .badge { font-size: 11px; font-weight: 600; padding: 2px 7px; border-radius: 6px; background: rgba(127,127,127,.14); margin-right: 6px; }
          .card { background: var(--card); border: 1px solid var(--border); border-radius: 10px; padding: 14px 16px; margin-bottom: 12px; }
          .card-head { display: flex; justify-content: space-between; flex-wrap: wrap; gap: 8px; margin-bottom: 10px; align-items: center; }
          .metrics { display: flex; gap: 12px; flex-wrap: wrap; font-size: 12.5px; font-variant-numeric: tabular-nums; }
          .transcript { font-size: 14.5px; line-height: 1.65; }
          .d-del { background: var(--del-bg); color: var(--warn); text-decoration: line-through; padding: 1px 3px; border-radius: 4px; }
          .d-ins { background: var(--ins-bg); color: var(--accent); padding: 1px 3px; border-radius: 4px; }
          .d-rep { background: var(--rep-bg); padding: 1px 4px; border-radius: 4px; }
          .d-rep del { color: var(--warn); text-decoration: line-through; }
          .d-rep ins { color: var(--good); text-decoration: none; font-weight: 600; }
          .meta-row { margin-top: 8px; font-size: 12.5px; }
          details { margin-top: 8px; }
          summary { cursor: pointer; font-size: 12.5px; color: var(--muted); }
          .subtext, .ref-text { background: rgba(127,127,127,.07); padding: 10px 12px; border-radius: 8px; font-size: 13px; margin: 6px 0 0; }
          .err { color: var(--warn); font-size: 13px; }
          .hidden { display: none !important; }
        </style>
        </head>
        <body>
        <div class="wrap">
          <h1>Frazia Local ASR Benchmark</h1>
          <div class="muted">\(esc(report.machineChip)), \(report.memoryGB) GB · Generated \(esc(report.generatedAtISO)) · \(report.entries.count) runs</div>
          \(refsHTML)
          <div class="controls">
            <label class="muted">Dict:
              <select id="f-dict"><option value="">All</option><option value="On">On</option><option value="Off">Off</option></select>
            </label>
            <label class="muted">Lang:
              <select id="f-lang"><option value="">All</option><option value="ru">ru</option><option value="auto">auto</option><option value="en">en</option></select>
            </label>
            <label class="muted">Cleanup:
              <select id="f-clean"><option value="">All</option><option value="Off">Raw ASR only</option><option value="On">With Cleanup/Arbiter</option></select>
            </label>
            <button onclick="sortBy('norm')">Sort by Norm WER</button>
            <button onclick="sortBy('exact')">Sort by Exact WER</button>
            <button onclick="sortBy('time')">Sort by Speed</button>
          </div>
          <table id="tbl">
            <thead>
              <tr>
                <th>Sample</th><th>Pipeline</th><th>Lang</th><th>Dict</th><th>Cleanup</th>
                <th class="num">Norm WER</th><th class="num">Exact WER</th><th class="num">Terms</th><th class="num">Time</th>
              </tr>
            </thead>
            <tbody>\(rowsHTML)</tbody>
          </table>
          <div id="cards">\(cardsHTML)</div>
        </div>
        <script>
          function applyFilters() {
            const d = document.getElementById('f-dict').value;
            const l = document.getElementById('f-lang').value;
            const c = document.getElementById('f-clean').value;
            for (const el of document.querySelectorAll('#tbl tbody tr, #cards .card')) {
              const show = (!d || el.dataset.dict === d) && (!l || el.dataset.lang === l) && (!c || el.dataset.cleanup === c);
              el.classList.toggle('hidden', !show);
            }
          }
          function sortBy(key) {
            const tbody = document.querySelector('#tbl tbody');
            const rows = Array.from(tbody.querySelectorAll('tr'));
            rows.sort((a, b) => parseFloat(a.dataset[key]) - parseFloat(b.dataset[key]));
            rows.forEach(r => tbody.appendChild(r));
            const cards = document.getElementById('cards');
            const list = Array.from(cards.querySelectorAll('.card'));
            list.sort((a, b) => parseFloat(a.dataset[key]) - parseFloat(b.dataset[key]));
            list.forEach(c => cards.appendChild(c));
          }
          document.getElementById('f-dict').onchange = applyFilters;
          document.getElementById('f-lang').onchange = applyFilters;
          document.getElementById('f-clean').onchange = applyFilters;
        </script>
        </body>
        </html>
        """
    }
}

// MARK: - Headless CLI Matrix Runner (Dev-Only)

@MainActor
enum DevBenchmarkRunner {
    struct Options {
        let inputURL: URL
        let referenceURL: URL?
        let customWords: String
        let compareWords: Bool
        let languages: [String]
        let speechModelIDs: [String]
        let cleanupModelIDs: [String]
        let cleanupModes: [TextCleanupMode]
        let includeCrossCheck: Bool
        let compareWhisperChunking: Bool
        let outputDirectory: URL
    }

    static func parseOptions(from arguments: [String], store: ModelStore = .shared) -> Options? {
        guard let idx = arguments.firstIndex(of: "--benchmark-matrix"), idx + 1 < arguments.count else {
            return nil
        }
        func flagValue(_ name: String) -> String? {
            guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }

        let inputURL = URL(fileURLWithPath: (arguments[idx + 1] as NSString).expandingTildeInPath)
        let refURL = flagValue("--reference").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }

        var customWords = ""
        if let rawWords = flagValue("--custom-words") {
            let expanded = (rawWords as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: expanded),
               let fileText = try? String(contentsOfFile: expanded, encoding: .utf8) {
                customWords = fileText.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                customWords = rawWords
            }
        }
        let compareWords = arguments.contains("--compare-words") && !customWords.isEmpty

        let languages: [String]
        if let raw = flagValue("--languages") {
            languages = raw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        } else {
            languages = ["ru"]
        }

        store.refresh()
        let speechModelIDs: [String]
        if let raw = flagValue("--models") {
            speechModelIDs = raw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { store.isDownloaded($0) }
        } else {
            let downloaded = store.downloadedSpeechModels.map(\.id)
            let strong = downloaded.filter { $0 != "tiny" && $0 != "base" }
            speechModelIDs = strong.isEmpty ? downloaded : strong
        }

        let cleanupModelIDs: [String]
        if let raw = flagValue("--cleanup-models") {
            cleanupModelIDs = raw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { store.isDownloaded($0) }
        } else {
            cleanupModelIDs = store.cleanupRows.filter(\.isDownloaded).map(\.model.id)
        }

        let cleanupModes: [TextCleanupMode]
        if let raw = flagValue("--cleanup-modes") {
            cleanupModes = raw.split(separator: ",").compactMap { TextCleanupMode(rawValue: String($0).trimmingCharacters(in: .whitespaces)) }
        } else {
            cleanupModes = [.off, .fixErrors, .polish]
        }

        let includeCrossCheck = arguments.contains("--cross-check")
        let compareWhisperChunking = arguments.contains("--compare-whisper-chunking")
        let outputDirectory = flagValue("--output")
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? BenchmarkStorage.newReportDirectory()

        return Options(
            inputURL: inputURL,
            referenceURL: refURL,
            customWords: customWords,
            compareWords: compareWords,
            languages: languages,
            speechModelIDs: speechModelIDs,
            cleanupModelIDs: cleanupModelIDs,
            cleanupModes: cleanupModes,
            includeCrossCheck: includeCrossCheck,
            compareWhisperChunking: compareWhisperChunking,
            outputDirectory: outputDirectory
        )
    }

    private struct ASRCacheKey: Hashable {
        let sampleName: String
        let modelID: String
        let language: String
        let customWords: String
        let vadChunking: Bool
    }

    private struct CachedASR {
        let text: String
        let seconds: Double
    }

    static func run(options: Options, store: ModelStore = .shared) async -> Int32 {
        let samples = discoverSamples(inputURL: options.inputURL, explicitReferenceURL: options.referenceURL)
        guard !samples.isEmpty else {
            fputs("benchmark-matrix: no readable audio files found at \(options.inputURL.path)\n", stderr)
            return 1
        }
        guard !options.speechModelIDs.isEmpty else {
            fputs("benchmark-matrix: no downloaded local speech models available\n", stderr)
            return 1
        }

        let keyTerms = CustomWordsParser.parse(options.customWords)
        let wordConfigs: [(used: Bool, words: String)] = options.compareWords
            ? [(false, ""), (true, options.customWords)]
            : [(!options.customWords.isEmpty, options.customWords)]

        var references: [String: String] = [:]
        var entries: [BenchmarkEntry] = []
        var asrCache: [ASRCacheKey: CachedASR] = [:]

        print("benchmark-matrix: \(samples.count) sample(s), \(options.speechModelIDs.count) speech model(s), \(options.cleanupModelIDs.count) cleanup model(s)")

        for sample in samples {
            guard let recording = await AudioEncoding.readAudioFile(sample.audioURL) else {
                fputs("benchmark-matrix: failed to decode \(sample.audioURL.path)\n", stderr)
                continue
            }
            if let ref = sample.referenceText {
                references[sample.name] = ref
            }
            guard let audio = try? await LocalTranscriptionPipeline.prepareSamples(recording.samples, trimSilence: true)
            else { return 1 }
            let trimmedSamples = audio.samples

            for language in options.languages {
                for wordConfig in wordConfigs {
                    // 1. Run each speech model solo (and cache raw text for cleanup & cross-check reuse).
                    for modelID in options.speechModelIDs {
                        guard let model = store.model(for: modelID), let engine = model.engine else { continue }
                        let chunkVariants: [Bool] = (engine == .whisper && options.compareWhisperChunking && trimmedSamples.count > 25 * 16000)
                            ? [false, true]
                            : [true]

                        for useChunking in chunkVariants {
                            let cacheKey = ASRCacheKey(
                                sampleName: sample.name,
                                modelID: modelID,
                                language: language,
                                customWords: wordConfig.words,
                                vadChunking: useChunking
                            )

                            let suffix = (engine == .whisper && !useChunking) ? " (no VAD chunk)" : ""
                            let soloLabel = "\(model.displayName)\(suffix)"
                            print("  → [\(sample.name)] \(soloLabel) | lang=\(language) | dict=\(wordConfig.used)")

                            let asrStart = ContinuousClock.now
                            do {
                                let raw = try await LocalTranscriptionPipeline.transcribeSingleModel(
                                    samples: trimmedSamples,
                                    chunkRanges: audio.chunkRanges,
                                    modelID: modelID,
                                    language: language,
                                    customWords: wordConfig.words,
                                    cleanupMode: .off,
                                    useWhisperBeamSearch: LocalTranscriptionPipeline.shouldUseBeamSearch(for: modelID),
                                    useVADChunking: useChunking,
                                    store: store
                                )
                                let cleaned = SpeechRecognition.clean(raw, provider: .local)
                                let secs = elapsedSeconds(from: asrStart)
                                asrCache[cacheKey] = CachedASR(text: cleaned, seconds: secs)

                                if options.cleanupModes.contains(.off) {
                                    let score = sample.referenceText.map {
                                        BenchmarkScorer.score(reference: $0, hypothesis: cleaned, keyTerms: keyTerms)
                                    }
                                    entries.append(BenchmarkEntry(
                                        id: UUID().uuidString,
                                        sampleName: sample.name,
                                        audioSeconds: recording.duration,
                                        label: soloLabel,
                                        primaryModelID: modelID,
                                        primaryModelName: model.displayName,
                                        primaryEngine: engine.title,
                                        secondaryModelID: nil,
                                        secondaryModelName: nil,
                                        cleanupModelID: nil,
                                        cleanupModelName: nil,
                                        cleanupMode: TextCleanupMode.off.rawValue,
                                        language: language,
                                        usedCustomWords: wordConfig.used,
                                        usedVADChunking: useChunking,
                                        rawText: cleaned,
                                        secondaryText: nil,
                                        finalText: cleaned,
                                        asrSeconds: secs,
                                        cleanupSeconds: 0,
                                        totalSeconds: secs,
                                        error: nil,
                                        score: score
                                    ))
                                }
                            } catch {
                                entries.append(BenchmarkEntry(
                                    id: UUID().uuidString,
                                    sampleName: sample.name,
                                    audioSeconds: recording.duration,
                                    label: soloLabel,
                                    primaryModelID: modelID,
                                    primaryModelName: model.displayName,
                                    primaryEngine: engine.title,
                                    secondaryModelID: nil,
                                    secondaryModelName: nil,
                                    cleanupModelID: nil,
                                    cleanupModelName: nil,
                                    cleanupMode: TextCleanupMode.off.rawValue,
                                    language: language,
                                    usedCustomWords: wordConfig.used,
                                    usedVADChunking: useChunking,
                                    rawText: "",
                                    secondaryText: nil,
                                    finalText: "",
                                    asrSeconds: elapsedSeconds(from: asrStart),
                                    cleanupSeconds: 0,
                                    totalSeconds: elapsedSeconds(from: asrStart),
                                    error: error.localizedDescription,
                                    score: nil
                                ))
                            }
                        }
                    }

                    // 2. Run single-ASR + Cleanup LLM combinations using cached raw transcripts.
                    let activeCleanupModes = options.cleanupModes.filter { $0 != .off }
                    for cleanupID in options.cleanupModelIDs {
                        guard let cleanupModel = store.model(for: cleanupID),
                              let cleanupDir = store.modelPath(for: cleanupID) else { continue }

                        for modelID in options.speechModelIDs {
                            guard let model = store.model(for: modelID), let engine = model.engine else { continue }
                            let cacheKey = ASRCacheKey(
                                sampleName: sample.name,
                                modelID: modelID,
                                language: language,
                                customWords: wordConfig.words,
                                vadChunking: true
                            )
                            guard let cached = asrCache[cacheKey], !cached.text.isEmpty else { continue }

                            for mode in activeCleanupModes {
                                let label = "\(model.displayName) + \(cleanupModel.displayName) (\(mode.rawValue))"
                                print("  → [\(sample.name)] \(label) | lang=\(language) | dict=\(wordConfig.used)")
                                let cleanStart = ContinuousClock.now
                                do {
                                    let refined = try await MLXTextPostProcessor.shared.cleanup(
                                        text: cached.text,
                                        modelDirectory: cleanupDir,
                                        mode: mode,
                                        language: language,
                                        customWords: wordConfig.words
                                    )
                                    let cleanSecs = elapsedSeconds(from: cleanStart)
                                    let score = sample.referenceText.map {
                                        BenchmarkScorer.score(reference: $0, hypothesis: refined, keyTerms: keyTerms)
                                    }
                                    entries.append(BenchmarkEntry(
                                        id: UUID().uuidString,
                                        sampleName: sample.name,
                                        audioSeconds: recording.duration,
                                        label: label,
                                        primaryModelID: modelID,
                                        primaryModelName: model.displayName,
                                        primaryEngine: engine.title,
                                        secondaryModelID: nil,
                                        secondaryModelName: nil,
                                        cleanupModelID: cleanupID,
                                        cleanupModelName: cleanupModel.displayName,
                                        cleanupMode: mode.rawValue,
                                        language: language,
                                        usedCustomWords: wordConfig.used,
                                        usedVADChunking: true,
                                        rawText: cached.text,
                                        secondaryText: nil,
                                        finalText: refined,
                                        asrSeconds: cached.seconds,
                                        cleanupSeconds: cleanSecs,
                                        totalSeconds: cached.seconds + cleanSecs,
                                        error: nil,
                                        score: score
                                    ))
                                } catch {
                                    let cleanSecs = elapsedSeconds(from: cleanStart)
                                    entries.append(BenchmarkEntry(
                                        id: UUID().uuidString,
                                        sampleName: sample.name,
                                        audioSeconds: recording.duration,
                                        label: label,
                                        primaryModelID: modelID,
                                        primaryModelName: model.displayName,
                                        primaryEngine: engine.title,
                                        secondaryModelID: nil,
                                        secondaryModelName: nil,
                                        cleanupModelID: cleanupID,
                                        cleanupModelName: cleanupModel.displayName,
                                        cleanupMode: mode.rawValue,
                                        language: language,
                                        usedCustomWords: wordConfig.used,
                                        usedVADChunking: true,
                                        rawText: cached.text,
                                        secondaryText: nil,
                                        finalText: "",
                                        asrSeconds: cached.seconds,
                                        cleanupSeconds: cleanSecs,
                                        totalSeconds: cached.seconds + cleanSecs,
                                        error: error.localizedDescription,
                                        score: nil
                                    ))
                                }
                            }
                        }

                        // 3. Run all unique 2-model cross-check pairs -> cleanup LLM arbiter.
                        if options.includeCrossCheck && options.speechModelIDs.count >= 2 {
                            let arbiterModes = activeCleanupModes.isEmpty ? [TextCleanupMode.fixErrors] : activeCleanupModes
                            for i in 0..<options.speechModelIDs.count {
                                for j in (i + 1)..<options.speechModelIDs.count {
                                    let idA = options.speechModelIDs[i]
                                    let idB = options.speechModelIDs[j]
                                    guard let modelA = store.model(for: idA),
                                          let modelB = store.model(for: idB),
                                          let cachedA = asrCache[ASRCacheKey(sampleName: sample.name, modelID: idA, language: language, customWords: wordConfig.words, vadChunking: true)],
                                          let cachedB = asrCache[ASRCacheKey(sampleName: sample.name, modelID: idB, language: language, customWords: wordConfig.words, vadChunking: true)] else {
                                        continue
                                    }
                                    for mode in arbiterModes {
                                        let label = "\(modelA.displayName) + \(modelB.displayName) → \(cleanupModel.displayName) (\(mode.rawValue))"
                                        print("  → [\(sample.name)] \(label) | lang=\(language) | dict=\(wordConfig.used)")
                                        let cleanStart = ContinuousClock.now
                                        do {
                                            let arbitrated = try await MLXTextPostProcessor.shared.arbitrate(
                                                primaryName: modelA.displayName,
                                                primaryText: cachedA.text,
                                                secondaryName: modelB.displayName,
                                                secondaryText: cachedB.text,
                                                modelDirectory: cleanupDir,
                                                mode: mode,
                                                language: language,
                                                customWords: wordConfig.words
                                            )
                                            let cleanSecs = elapsedSeconds(from: cleanStart)
                                            let asrSecs = cachedA.seconds + cachedB.seconds
                                            let score = sample.referenceText.map {
                                                BenchmarkScorer.score(reference: $0, hypothesis: arbitrated, keyTerms: keyTerms)
                                            }
                                            entries.append(BenchmarkEntry(
                                                id: UUID().uuidString,
                                                sampleName: sample.name,
                                                audioSeconds: recording.duration,
                                                label: label,
                                                primaryModelID: idA,
                                                primaryModelName: modelA.displayName,
                                                primaryEngine: "Cross-check",
                                                secondaryModelID: idB,
                                                secondaryModelName: modelB.displayName,
                                                cleanupModelID: cleanupID,
                                                cleanupModelName: cleanupModel.displayName,
                                                cleanupMode: mode.rawValue,
                                                language: language,
                                                usedCustomWords: wordConfig.used,
                                                usedVADChunking: true,
                                                rawText: cachedA.text,
                                                secondaryText: cachedB.text,
                                                finalText: arbitrated,
                                                asrSeconds: asrSecs,
                                                cleanupSeconds: cleanSecs,
                                                totalSeconds: asrSecs + cleanSecs,
                                                error: nil,
                                                score: score
                                            ))
                                        } catch {
                                            let cleanSecs = elapsedSeconds(from: cleanStart)
                                            let asrSecs = cachedA.seconds + cachedB.seconds
                                            entries.append(BenchmarkEntry(
                                                id: UUID().uuidString,
                                                sampleName: sample.name,
                                                audioSeconds: recording.duration,
                                                label: label,
                                                primaryModelID: idA,
                                                primaryModelName: modelA.displayName,
                                                primaryEngine: "Cross-check",
                                                secondaryModelID: idB,
                                                secondaryModelName: modelB.displayName,
                                                cleanupModelID: cleanupID,
                                                cleanupModelName: cleanupModel.displayName,
                                                cleanupMode: mode.rawValue,
                                                language: language,
                                                usedCustomWords: wordConfig.used,
                                                usedVADChunking: true,
                                                rawText: cachedA.text,
                                                secondaryText: cachedB.text,
                                                finalText: "",
                                                asrSeconds: asrSecs,
                                                cleanupSeconds: cleanSecs,
                                                totalSeconds: asrSecs + cleanSecs,
                                                error: error.localizedDescription,
                                                score: nil
                                            ))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        let hw = MacHardware.current
        let report = BenchmarkReport(
            generatedAtISO: ISO8601DateFormatter().string(from: Date()),
            machineChip: hw.chipName,
            memoryGB: hw.memoryGB,
            customWords: options.customWords,
            references: references,
            entries: entries
        )

        do {
            let files = try BenchmarkReportWriter.write(report, to: options.outputDirectory)
            print("benchmark-matrix: DONE (\(entries.count) runs)")
            print("  JSON: \(files.json.path)")
            print("  MD:   \(files.markdown.path)")
            print("  HTML: \(files.html.path)")
            return 0
        } catch {
            fputs("benchmark-matrix: failed to write report: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private struct SampleItem {
        let name: String
        let audioURL: URL
        let referenceText: String?
    }

    private static func discoverSamples(inputURL: URL, explicitReferenceURL: URL?) -> [SampleItem] {
        let supportedExts: Set<String> = ["wav", "m4a", "mp3", "aac", "caf", "aiff", "flac"]
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: inputURL.path, isDirectory: &isDir) else { return [] }

        if !isDir.boolValue {
            let refURL = explicitReferenceURL ?? inputURL.deletingPathExtension().appendingPathExtension("txt")
            let refText = try? String(contentsOf: refURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            return [SampleItem(
                name: inputURL.deletingPathExtension().lastPathComponent,
                audioURL: inputURL,
                referenceText: refText?.isEmpty == true ? nil : refText
            )]
        }

        let contents = (try? FileManager.default.contentsOfDirectory(
            at: inputURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return contents
            .filter { supportedExts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { url in
                let sidecar = url.deletingPathExtension().appendingPathExtension("txt")
                let refText = try? String(contentsOf: sidecar, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                return SampleItem(
                    name: url.deletingPathExtension().lastPathComponent,
                    audioURL: url,
                    referenceText: refText?.isEmpty == true ? nil : refText
                )
            }
    }

    private static func elapsedSeconds(from start: ContinuousClock.Instant) -> Double {
        let d = start.duration(to: .now).components
        return Double(d.seconds) + Double(d.attoseconds) / 1e18
    }
}
#endif
