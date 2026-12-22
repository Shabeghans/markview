import Foundation

enum JSONFormatting {
    static let indent = "  "
    private static let tokenPattern = #/"(?:\\[\s\S]|[^"\\])*"|[{}\[\],:]|[^\s{}\[\],:"]+/#

    /// Change structural whitespace without rewriting keys, string escapes, or number literals.
    static func pretty(_ source: String) throws -> String {
        _ = try JSONSerialization.jsonObject(with: Data(source.utf8), options: .fragmentsAllowed)
        let tokens = source.matches(of: tokenPattern).map(\.output)
        let newline = source.contains("\r\n") ? "\r\n" : "\n"
        var output = ""
        output.reserveCapacity(source.utf8.count)
        var depth = 0
        var previous: Substring = ""
        func startLine() {
            output += newline + String(repeating: indent, count: max(0, depth))
        }
        for token in tokens {
            switch token {
            case "}", "]":
                depth -= 1
                if previous != "{" && previous != "[" { startLine() }
            default:
                if previous == "{" || previous == "[" || previous == "," { startLine() }
            }
            output += token
            if token == "{" || token == "[" { depth += 1 }
            if token == ":" { output += " " }
            previous = token
        }
        if source.last?.isNewline == true { output += newline }
        return output
    }
}
