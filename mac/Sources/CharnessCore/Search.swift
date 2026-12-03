// Thread search (⌘K): finds threads by their title and by what was said in them (the user's messages and
// Claude's answers; not tool output, which is mostly noise). Case and accents don't matter ("cancion" finds
// "Canción"), and every word typed has to appear somewhere in the thread, in any order. Threads whose title
// matches come first, then the rest, each group most recently used first. With nothing typed it lists the most
// recent threads, so ⌘K, ↓, ↩ also works as a quick switcher.

import Foundation

public enum ThreadSearch {
    public struct Hit: Equatable {
        public var threadId: String
        public var projectId: String
        public var title: String
        /// A line of the conversation around the first match, when the title alone didn't match.
        public var snippet: String?
        public var archived: Bool
        public var updatedAt: Double

        public init(threadId: String, projectId: String, title: String, snippet: String?, archived: Bool, updatedAt: Double) {
            self.threadId = threadId
            self.projectId = projectId
            self.title = title
            self.snippet = snippet
            self.archived = archived
            self.updatedAt = updatedAt
        }

        public init(raw: JSONValue) {
            threadId = raw.text("threadId")
            projectId = raw.text("projectId")
            title = raw.text("title")
            snippet = raw.objectValue?["snippet"]?.stringValue
            archived = raw.objectValue?["archived"]?.boolValue ?? false
            updatedAt = raw.objectValue?["updatedAt"]?.doubleValue ?? 0
        }

        public var json: JSONValue {
            var o: JSONObject = ["threadId": .string(threadId), "projectId": .string(projectId), "title": .string(title)]
            if let snippet { o["snippet"] = .string(snippet) }
            if archived { o["archived"] = .bool(true) }
            o["updatedAt"] = .number(updatedAt)
            return .object(o)
        }
    }

    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// The words typed, without extra spaces.
    public static func words(_ query: String) -> [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// The text a thread can be found by: the user's messages and the text of Claude's answers.
    public static func texts(_ messages: [JSONValue]) -> [String] {
        var out: [String] = []
        for m in messages {
            guard let o = m.objectValue else { continue }
            switch o["role"]?.stringValue {
            case "user":
                if let t = o["text"]?.stringValue, !t.isEmpty { out.append(t) }
            case "assistant":
                for b in o["blocks"]?.arrayValue ?? [] where b.objectValue?["type"]?.stringValue == "text" {
                    if let t = b.objectValue?["text"]?.stringValue, !t.isEmpty { out.append(t) }
                }
            default:
                break
            }
        }
        return out
    }

    /// Searches `threads`; `messages` gives a thread's messages (only asked for when its title doesn't match).
    public static func search(_ query: String, threads: [ChatThread], messages: (String) -> [JSONValue],
                              limit: Int = 40) -> [Hit] {
        let ws = words(query)
        let recent = threads.sorted { $0.updatedAt > $1.updatedAt }
        func hit(_ t: ChatThread, _ snippet: String?) -> Hit {
            Hit(threadId: t.id, projectId: t.projectId, title: t.title, snippet: snippet, archived: t.archived, updatedAt: t.updatedAt)
        }
        if ws.isEmpty {
            return recent.filter { !$0.archived }.prefix(limit).map { hit($0, nil) }
        }
        var byTitle: [Hit] = []
        var byText: [Hit] = []
        for t in recent {
            if ws.allSatisfy({ t.title.range(of: $0, options: options) != nil }) {
                byTitle.append(hit(t, nil))
                continue
            }
            if byText.count >= limit { continue }
            let said = texts(messages(t.id))
            // every word in the title or the conversation
            let found = ws.allSatisfy { w in
                t.title.range(of: w, options: options) != nil || said.contains { $0.range(of: w, options: options) != nil }
            }
            guard found else { continue }
            let firstWord = ws.first { t.title.range(of: $0, options: options) == nil } ?? ws[0]
            byText.append(hit(t, said.lazy.compactMap { ThreadSearch.snippet($0, around: firstWord) }.first))
        }
        return Array((byTitle + byText).prefix(limit))
    }

    /// One line around the first place `word` appears in `text`: a few words before it, more after, with "…"
    /// where it was cut. Spaces and line breaks become single spaces. Nil if it isn't there.
    public static func snippet(_ text: String, around word: String, before: Int = 30, after: Int = 90) -> String? {
        guard let r = text.range(of: word, options: options) else { return nil }
        var start = text.index(r.lowerBound, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
        var end = text.index(r.upperBound, offsetBy: after, limitedBy: text.endIndex) ?? text.endIndex
        // don't cut a word in half
        if start > text.startIndex {
            if let space = text[start..<r.lowerBound].firstIndex(where: { $0.isWhitespace }) { start = text.index(after: space) }
        }
        if end < text.endIndex {
            if let space = text[r.upperBound..<end].lastIndex(where: { $0.isWhitespace }) { end = space }
        }
        let middle = text[start..<end].split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return (start > text.startIndex ? "…" : "") + middle + (end < text.endIndex ? "…" : "")
    }
}

// MARK: - edits as diffs

/// How an Edit tool call changed a file, line by line: the lines both versions share stay plain, so a one-line
/// change in a 20-line block shows as one red and one green line instead of 20 of each.
public enum EditDiff {
    public enum Kind: Equatable { case same, del, add }

    public struct Line: Equatable {
        public var kind: Kind
        public var text: String
        /// Where the line is in the old text (same, del) or the new one (add), counting from 0.
        public var index: Int
        public init(_ kind: Kind, _ text: String, _ index: Int) {
            self.kind = kind
            self.text = text
            self.index = index
        }
    }

    /// Past this many old × new lines, it doesn't look for shared lines in the middle (only at the ends).
    static let maxCells = 250_000

    public static func lines(old: String, new: String) -> [Line] {
        let a = old.components(separatedBy: "\n")
        let b = new.components(separatedBy: "\n")
        // shared lines at the start and the end
        var head = 0
        while head < a.count && head < b.count && a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < a.count - head && tail < b.count - head && a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
        var out: [Line] = (0..<head).map { Line(.same, a[$0], $0) }
        let am = Array(a[head..<(a.count - tail)])
        let bm = Array(b[head..<(b.count - tail)])
        out += middle(am, bm, offsetA: head, offsetB: head)
        out += (0..<tail).map { i in let k = a.count - tail + i; return Line(.same, a[k], k) }
        return out
    }

    /// The changed middle: a longest-common-subsequence diff, or every old line then every new one if it's big.
    private static func middle(_ a: [String], _ b: [String], offsetA: Int, offsetB: Int) -> [Line] {
        let n = a.count, m = b.count
        if n == 0 || m == 0 || n * m > maxCells {
            return a.enumerated().map { Line(.del, $0.element, offsetA + $0.offset) }
                + b.enumerated().map { Line(.add, $0.element, offsetB + $0.offset) }
        }
        // lcs[i][j]: shared lines in a[i...] and b[j...]
        var lcs = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var out: [Line] = []
        var i = 0, j = 0
        while i < n || j < m {
            if i < n && j < m && a[i] == b[j] {
                out.append(Line(.same, a[i], offsetA + i)); i += 1; j += 1
            } else if i < n && (j == m || lcs[i + 1][j] >= lcs[i][j + 1]) {
                // on a tie, removed lines before added ones, as git shows them
                out.append(Line(.del, a[i], offsetA + i)); i += 1
            } else {
                out.append(Line(.add, b[j], offsetB + j)); j += 1
            }
        }
        return out
    }
}

// MARK: - colors by line

extension Syntax {
    /// The language a file's name says it's in ("app.tsx" → "tsx"), as a name `highlight` knows; "" otherwise.
    public static func languageName(forPath path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        let ext = String(name[name.index(after: dot)...]).lowercased()
        return language(ext) == nil ? "" : ext
    }

    /// The code colored as a whole (so a comment or string over several lines is colored right), then cut into
    /// lines: one list of runs per line, without the line breaks.
    public static func highlightLines(_ code: String, language name: String) -> [[SyntaxToken]] {
        var lines: [[SyntaxToken]] = [[]]
        for t in highlight(code, language: name) {
            let parts = t.text.components(separatedBy: "\n")
            for (k, part) in parts.enumerated() {
                if k > 0 { lines.append([]) }
                if !part.isEmpty { lines[lines.count - 1].append(SyntaxToken(text: part, kind: t.kind)) }
            }
        }
        return lines
    }
}
