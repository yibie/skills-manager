import Foundation

enum SkillParser {

    struct ParseResult: Sendable {
        let frontmatter: [String: String]
        let body: String
    }

    static func parse(fileAt url: URL) throws -> ParseResult {
        let content = try String(contentsOf: url, encoding: .utf8)
        return parse(content: content)
    }

    static func parse(content: String) -> ParseResult {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)

        guard trimmed.hasPrefix("---") else {
            return ParseResult(frontmatter: [:], body: content)
        }

        let lines = content.components(separatedBy: "\n")
        var frontmatterLines: [String] = []
        var bodyStartIndex = 0
        var foundEnd = false

        // Skip first "---"
        for i in 1..<lines.count {
            if lines[i].trimmingCharacters(in: .whitespaces) == "---" {
                bodyStartIndex = i + 1
                foundEnd = true
                break
            }
            frontmatterLines.append(lines[i])
        }

        guard foundEnd else {
            return ParseResult(frontmatter: [:], body: content)
        }

        let fm = parseFrontmatter(frontmatterLines)
        let body = lines[bodyStartIndex...].joined(separator: "\n")
        return ParseResult(frontmatter: fm, body: body)
    }

    /// A small YAML subset: `key: value`, quoted values, and `>` / `|` block scalars with their
    /// indented lines. A top-level key wins over the same key nested under another one; nested
    /// keys only fill gaps (OpenClaw keeps `version` under `metadata`).
    static func parseFrontmatter(_ lines: [String]) -> [String: String] {
        var topLevel: [String: String] = [:]
        var nested: [String: String] = [:]
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            let indent = line.prefix { $0 == " " || $0 == "\t" }.count
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !key.hasPrefix("-"), !key.hasPrefix("#"), !key.contains(" ") else { continue }
            var value = parts[1].trimmingCharacters(in: .whitespaces)

            // Block scalar or plain value continued on more-indented lines.
            var continuation: [String] = []
            while index < lines.count {
                let next = lines[index]
                let nextIndent = next.prefix { $0 == " " || $0 == "\t" }.count
                let isBlank = next.trimmingCharacters(in: .whitespaces).isEmpty
                guard isBlank || nextIndent > indent else { break }
                // A nested mapping under an empty value is its own keys, not text.
                if value.isEmpty, next.trimmingCharacters(in: .whitespaces).range(of: #"^[A-Za-z0-9_-]+:"#, options: .regularExpression) != nil {
                    break
                }
                continuation.append(next.trimmingCharacters(in: .whitespaces))
                index += 1
            }
            if let style = value.first, value.count <= 2, style == ">" || style == "|" {
                value = blockScalar(continuation, literal: style == "|")
            } else if !continuation.isEmpty, !value.isEmpty {
                value = ([value] + continuation).filter { !$0.isEmpty }.joined(separator: " ")
            }
            if value.count >= 2,
               (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
            if indent == 0 {
                topLevel[key] = value
            } else if nested[key] == nil {
                nested[key] = value
            }
        }
        return nested.merging(topLevel) { _, top in top }
    }

    /// `|` keeps line breaks; `>` folds lines into spaces and keeps blank lines as breaks.
    private static func blockScalar(_ lines: [String], literal: Bool) -> String {
        var trimmed = lines
        while trimmed.last?.isEmpty == true { trimmed.removeLast() }
        if literal { return trimmed.joined(separator: "\n") }
        var paragraphs: [String] = []
        var current: [String] = []
        for line in trimmed {
            if line.isEmpty {
                paragraphs.append(current.joined(separator: " "))
                current = []
            } else {
                current.append(line)
            }
        }
        paragraphs.append(current.joined(separator: " "))
        return paragraphs.joined(separator: "\n")
    }
}
