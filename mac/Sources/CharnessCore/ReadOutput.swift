// What the Read tool returns, taken apart so the app can color it: Claude Code numbers every line of the file
// ("     1→import Foundation", right-aligned, then an arrow; older versions used a tab). Anything after the
// numbered lines (a note Claude Code adds, say) is kept as it is.

import Foundation

public enum ReadOutput {
    public struct Parsed: Equatable {
        /// Each line's number, as Claude Code wrote it (without the padding).
        public var numbers: [String]
        /// The file's lines, joined with line breaks.
        public var code: String
        /// What came after the numbered lines, trimmed ("" if nothing).
        public var rest: String

        public init(numbers: [String], code: String, rest: String) {
            self.numbers = numbers
            self.code = code
            self.rest = rest
        }
    }

    /// Nil unless the output starts with a numbered line.
    public static func parse(_ output: String) -> Parsed? {
        var numbers: [String] = []
        var code: [String] = []
        let lines = output.components(separatedBy: "\n")
        var k = 0
        while k < lines.count, let (n, text) = numbered(lines[k]) {
            numbers.append(n)
            code.append(text)
            k += 1
        }
        guard !numbers.isEmpty else { return nil }
        let rest = lines[k...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return Parsed(numbers: numbers, code: code.joined(separator: "\n"), rest: rest)
    }

    /// "   12→text" or "   12\ttext" → ("12", "text").
    static func numbered(_ line: String) -> (String, String)? {
        let s = line.drop { $0 == " " }
        let digits = s.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 7 else { return nil }
        let after = s.dropFirst(digits.count)
        guard let sep = after.first, sep == "→" || sep == "\t" else { return nil }
        return (String(digits), String(after.dropFirst()))
    }
}
