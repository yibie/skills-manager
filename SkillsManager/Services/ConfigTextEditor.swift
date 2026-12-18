import Foundation

/// Why `ConfigTextEditor` refused to read or edit a harness config file.
///
/// A refusal means "leave the file alone": callers show the entry the user can add by hand
/// and never fall back to rewriting the whole file.
enum ConfigEditRefusal: Error, Equatable, LocalizedError {
    /// The text is not JSON or JSONC (comments and trailing commas are allowed).
    case unparseable(offset: Int, reason: String)
    /// A value on the path exists but has a type the operation cannot handle.
    case unexpectedType(path: [String])
    /// An object on the path holds the same key more than once, so the target is ambiguous.
    case ambiguousDuplicateKey(path: [String])
    /// The path is empty.
    case invalidPath

    var errorDescription: String? {
        switch self {
        case let .unparseable(offset, reason):
            return String(localized: "The config file could not be read at byte \(offset): \(reason).")
        case let .unexpectedType(path):
            return String(localized: "The config value at \(Self.describe(path)) has an unexpected type.")
        case let .ambiguousDuplicateKey(path):
            return String(localized: "The config key \(Self.describe(path)) appears more than once.")
        case .invalidPath:
            return String(localized: "The config path is empty.")
        }
    }

    private static func describe(_ path: [String]) -> String {
        path.isEmpty ? String(localized: "the top level") : "`" + path.joined(separator: " › ") + "`"
    }
}

/// Edits harness config files (JSON or JSONC) without re-serializing them.
///
/// Every edit replaces, inserts or deletes only the bytes of the entry it changes. Key
/// order, comments, whitespace and trailing commas elsewhere in the file stay byte for
/// byte. Paths name object keys from the top level down; a key may itself contain dots
/// (`["amp.skills.path"]`). Missing objects along a path are created.
///
/// The editor works on text only. Reading files, backups and atomic writes belong to the
/// caller.
enum ConfigTextEditor {
    // MARK: - Edits

    /// Sets a string value. Returns the text unchanged if the value is already equal.
    static func setString(_ value: String, at path: [String], in text: String) throws -> String {
        try setScalar(
            literal: encode(value),
            at: path,
            in: text,
            accepts: { if case .string = $0 { return true }; return false },
            isEqual: { if case let .string(existing) = $0 { return existing == value }; return false }
        )
    }

    /// Sets a boolean value. Returns the text unchanged if the value is already equal.
    static func setBool(_ value: Bool, at path: [String], in text: String) throws -> String {
        try setScalar(
            literal: value ? "true" : "false",
            at: path,
            in: text,
            accepts: { if case .bool = $0 { return true }; return false },
            isEqual: { if case let .bool(existing) = $0 { return existing == value }; return false }
        )
    }

    /// Removes a key. Returns the text unchanged if the key, or an object on its path, is
    /// missing.
    static func removeKey(at path: [String], in text: String) throws -> String {
        guard !path.isEmpty else { throw ConfigEditRefusal.invalidPath }
        let document = try Document(text)
        guard let root = document.root else { return text }
        switch try document.locate(path, from: root) {
        case .missing:
            return text
        case let .existing(parent, index):
            return document.applying(document.removalEdits(in: parent, at: index))
        }
    }

    /// Appends a string to an array, creating the array if it is missing. Returns the text
    /// unchanged if the array already contains the string.
    static func appendString(_ value: String, toArrayAt path: [String], in text: String) throws -> String {
        guard !path.isEmpty else { throw ConfigEditRefusal.invalidPath }
        let document = try Document(text)
        let literal = encode(value)
        guard let root = document.root else {
            return document.creatingRoot(keys: path[...], leaf: "[\(literal)]")
        }
        switch try document.locate(path, from: root) {
        case let .missing(object, remaining):
            return document.applying(document.insertionEdits(into: object) { indent in
                document.renderMember(keys: remaining, leaf: "[\(literal)]", indent: indent)
            })
        case let .existing(parent, index):
            let array = parent.items[index].node
            guard case let .array(elements) = array.kind else {
                throw ConfigEditRefusal.unexpectedType(path: path)
            }
            if elements.contains(where: { $0.node.kind == .string(value) }) { return text }
            return document.applying(document.insertionEdits(into: array) { _ in literal })
        }
    }

    /// Removes every occurrence of a string from an array. Returns the text unchanged if the
    /// array is missing or does not contain the string.
    static func removeString(_ value: String, fromArrayAt path: [String], in text: String) throws -> String {
        guard !path.isEmpty else { throw ConfigEditRefusal.invalidPath }
        var current = text
        while true {
            let document = try Document(current)
            guard let root = document.root else { return current }
            guard case let .existing(parent, index) = try document.locate(path, from: root) else {
                return current
            }
            let array = parent.items[index].node
            guard case let .array(elements) = array.kind else {
                throw ConfigEditRefusal.unexpectedType(path: path)
            }
            guard let position = elements.firstIndex(where: { $0.node.kind == .string(value) }) else {
                return current
            }
            current = document.applying(document.removalEdits(in: array, at: position))
        }
    }

    // MARK: - Reads

    /// The string at `path`, or `nil` if it is missing.
    static func string(at path: [String], in text: String) throws -> String? {
        guard let node = try value(at: path, in: text) else { return nil }
        guard case let .string(value) = node.kind else {
            throw ConfigEditRefusal.unexpectedType(path: path)
        }
        return value
    }

    /// The boolean at `path`, or `nil` if it is missing.
    static func bool(at path: [String], in text: String) throws -> Bool? {
        guard let node = try value(at: path, in: text) else { return nil }
        guard case let .bool(value) = node.kind else {
            throw ConfigEditRefusal.unexpectedType(path: path)
        }
        return value
    }

    /// The string elements of the array at `path`, or `nil` if it is missing.
    /// Elements of other types (for example Pi's `{"source": …}` objects) are skipped.
    static func stringElements(at path: [String], in text: String) throws -> [String]? {
        guard let node = try value(at: path, in: text) else { return nil }
        guard case let .array(elements) = node.kind else {
            throw ConfigEditRefusal.unexpectedType(path: path)
        }
        return elements.compactMap {
            if case let .string(value) = $0.node.kind { return value }
            return nil
        }
    }

    /// One element of a JSON array, as far as the native adapters need to read it.
    enum ArrayElement: Equatable, Sendable {
        case string(String)
        /// An object element. `source` is its string `source` field, if any. `emptySkills`
        /// is true when it has `"skills": []` (Pi's "hide every Skill" form).
        case object(source: String?, emptySkills: Bool)
        case other
    }

    /// Every element of the array at `path`, in order, or `nil` if it is missing.
    static func arrayElements(at path: [String], in text: String) throws -> [ArrayElement]? {
        guard let node = try value(at: path, in: text) else { return nil }
        guard case let .array(elements) = node.kind else {
            throw ConfigEditRefusal.unexpectedType(path: path)
        }
        return elements.map { element in
            switch element.node.kind {
            case let .string(value):
                return .string(value)
            case let .object(members):
                var source: String?
                var emptySkills = false
                for member in members {
                    if member.key == "source", case let .string(value) = member.node.kind { source = value }
                    if member.key == "skills", case let .array(items) = member.node.kind { emptySkills = items.isEmpty }
                }
                return .object(source: source, emptySkills: emptySkills)
            default:
                return .other
            }
        }
    }

    /// The keys with boolean values in the object at `path`, or `nil` if it is missing.
    /// Keys with values of other types are skipped.
    static func boolMap(at path: [String], in text: String) throws -> [String: Bool]? {
        guard let node = try value(at: path, in: text) else { return nil }
        guard case let .object(members) = node.kind else {
            throw ConfigEditRefusal.unexpectedType(path: path)
        }
        var result: [String: Bool] = [:]
        var seen: Set<String> = []
        for member in members {
            guard seen.insert(member.key!).inserted else {
                throw ConfigEditRefusal.ambiguousDuplicateKey(path: path + [member.key!])
            }
            if case let .bool(value) = member.node.kind {
                result[member.key!] = value
            }
        }
        return result
    }

    // MARK: - Private

    private static func value(at path: [String], in text: String) throws -> Node? {
        guard !path.isEmpty else { throw ConfigEditRefusal.invalidPath }
        let document = try Document(text)
        guard let root = document.root else { return nil }
        switch try document.locate(path, from: root) {
        case .missing:
            return nil
        case let .existing(parent, index):
            return parent.items[index].node
        }
    }

    private static func setScalar(
        literal: String,
        at path: [String],
        in text: String,
        accepts: (Node.Kind) -> Bool,
        isEqual: (Node.Kind) -> Bool
    ) throws -> String {
        guard !path.isEmpty else { throw ConfigEditRefusal.invalidPath }
        let document = try Document(text)
        guard let root = document.root else {
            return document.creatingRoot(keys: path[...], leaf: literal)
        }
        switch try document.locate(path, from: root) {
        case let .missing(object, remaining):
            return document.applying(document.insertionEdits(into: object) { indent in
                document.renderMember(keys: remaining, leaf: literal, indent: indent)
            })
        case let .existing(parent, index):
            let node = parent.items[index].node
            if isEqual(node.kind) { return text }
            guard accepts(node.kind) else { throw ConfigEditRefusal.unexpectedType(path: path) }
            return document.applying([Edit(range: node.start..<node.end, text: literal)])
        }
    }

    /// Encodes a string as a JSON string literal. Non-ASCII text is kept as is.
    static func encode(_ value: String) -> String {
        var output = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case "\u{08}": output += "\\b"
            case "\u{0C}": output += "\\f"
            default:
                if scalar.value < 0x20 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output + "\""
    }
}

// MARK: - Syntax tree with byte spans

private struct Node {
    enum Kind: Equatable {
        case object([Item])
        case array([Item])
        case string(String)
        case number
        case bool(Bool)
        case null
    }

    let kind: Kind
    /// Byte offset of the first byte of the value (the brace or bracket for containers).
    let start: Int
    /// Byte offset just past the value (just past the closing brace or bracket).
    let end: Int

    var items: [Item] {
        switch kind {
        case let .object(items), let .array(items): return items
        default: return []
        }
    }
}

/// An object member or an array element.
private struct Item: Equatable {
    /// The decoded key for object members, `nil` for array elements.
    let key: String?
    /// Byte offset where the item starts: the key's opening quote, or the value start.
    let start: Int
    let node: Node
    /// Byte offset of the comma after the item, if there is one.
    let comma: Int?

    var end: Int { node.end }
}

extension Node: Equatable {
    static func == (lhs: Node, rhs: Node) -> Bool {
        lhs.kind == rhs.kind && lhs.start == rhs.start && lhs.end == rhs.end
    }
}

private struct Edit {
    let range: Range<Int>
    let text: String
}

private enum Location {
    case existing(parent: Node, index: Int)
    case missing(object: Node, remaining: ArraySlice<String>)
}

// MARK: - Document

private struct Document {
    let bytes: [UInt8]
    let root: Node?
    let newline: String
    let indentUnit: String

    init(_ text: String) throws {
        let bytes = Array(text.utf8)
        var parser = Parser(bytes: bytes)
        self.bytes = bytes
        self.root = try parser.parseDocument()
        self.newline = Self.containsCRLF(bytes) ? "\r\n" : "\n"
        self.indentUnit = Self.inferIndentUnit(bytes: bytes, root: root)
    }

    // MARK: Lookup

    func locate(_ path: [String], from root: Node) throws -> Location {
        guard case .object = root.kind else { throw ConfigEditRefusal.unexpectedType(path: []) }
        var object = root
        for (depth, key) in path.enumerated() {
            let prefix = Array(path[...depth])
            let matches = object.items.indices.filter { object.items[$0].key == key }
            if matches.count > 1 { throw ConfigEditRefusal.ambiguousDuplicateKey(path: prefix) }
            guard let index = matches.first else {
                return .missing(object: object, remaining: path[depth...])
            }
            if depth == path.count - 1 {
                return .existing(parent: object, index: index)
            }
            let next = object.items[index].node
            guard case .object = next.kind else { throw ConfigEditRefusal.unexpectedType(path: prefix) }
            object = next
        }
        preconditionFailure("locate requires a non-empty path")
    }

    // MARK: Rendering

    /// Renders `"k1": { "k2": leaf }` with the given indentation for the first key's line.
    func renderMember(keys: ArraySlice<String>, leaf: String, indent: String) -> String {
        let key = ConfigTextEditor.encode(keys.first!)
        let rest = keys.dropFirst()
        if rest.isEmpty { return "\(key): \(leaf)" }
        let inner = indent + indentUnit
        return "\(key): {" + newline + inner + renderMember(keys: rest, leaf: leaf, indent: inner)
            + newline + indent + "}"
    }

    /// Builds a new top-level object. Any comments already in the file are kept above it.
    func creatingRoot(keys: ArraySlice<String>, leaf: String) -> String {
        var prefix = String(decoding: bytes, as: UTF8.self)
        while let last = prefix.last, last.isWhitespace { prefix.removeLast() }
        let object = "{" + newline + indentUnit
            + renderMember(keys: keys, leaf: leaf, indent: indentUnit) + newline + "}" + newline
        return prefix.isEmpty ? object : prefix + newline + object
    }

    // MARK: Insertion

    func insertionEdits(into container: Node, render: (String) -> String) -> [Edit] {
        let open = container.start
        let close = container.end - 1
        let isObject: Bool = { if case .object = container.kind { return true }; return false }()
        let multiline = bytes[open..<close].contains(0x0A)
        let items = container.items

        guard let last = items.last else {
            let indent = lineIndent(at: open) + indentUnit
            if multiline {
                return [Edit(range: open + 1..<open + 1, text: newline + indent + render(indent))]
            }
            if isObject {
                let inner = open + 1..<close
                let entry = newline + indent + render(indent) + newline + lineIndent(at: open)
                let blank = bytes[inner].allSatisfy { $0 == 0x20 || $0 == 0x09 }
                return [Edit(range: blank ? inner : open + 1..<open + 1, text: entry)]
            }
            return [Edit(range: open + 1..<open + 1, text: render(""))]
        }

        guard multiline else {
            if let comma = last.comma {
                return [Edit(range: comma + 1..<comma + 1, text: " " + render("") + ",")]
            }
            return [Edit(range: last.end..<last.end, text: ", " + render(""))]
        }

        let indent = isOnOwnLine(last.start) ? lineIndent(at: last.start) : lineIndent(at: open) + indentUnit
        if let comma = last.comma {
            let position = lineEnd(after: comma + 1, before: close) ?? comma + 1
            return [Edit(range: position..<position, text: newline + indent + render(indent) + ",")]
        }
        let entry = newline + indent + render(indent)
        guard let position = lineEnd(after: last.end, before: close), position != last.end else {
            return [Edit(range: last.end..<last.end, text: "," + entry)]
        }
        return [
            Edit(range: position..<position, text: entry),
            Edit(range: last.end..<last.end, text: ","),
        ]
    }

    // MARK: Removal

    func removalEdits(in container: Node, at index: Int) -> [Edit] {
        let items = container.items
        let item = items[index]

        if let comma = item.comma {
            var lower = item.start
            var upper = skipSpaces(from: comma + 1)
            if isOnOwnLine(item.start), let afterNewline = consumeNewline(at: upper) {
                lower = lineStart(of: item.start)
                upper = afterNewline
            }
            return [Edit(range: lower..<upper, text: "")]
        }
        if index > 0, let previousComma = items[index - 1].comma {
            // Remove only the comma and the item itself, so a comment after the previous item
            // stays byte for byte.
            var lower = item.start
            if isOnOwnLine(item.start) {
                lower = lineStart(of: item.start)
                if lower > previousComma + 1, bytes[lower - 1] == UInt8(ascii: "\n") { lower -= 1 }
                if lower > previousComma + 1, bytes[lower - 1] == UInt8(ascii: "\r") { lower -= 1 }
            } else {
                while lower > previousComma + 1, bytes[lower - 1] == UInt8(ascii: " ") || bytes[lower - 1] == UInt8(ascii: "\t") {
                    lower -= 1
                }
            }
            return [
                Edit(range: lower..<item.end, text: ""),
                Edit(range: previousComma..<(previousComma + 1), text: ""),
            ]
        }
        // The only item, without a trailing comma.
        let afterSpaces = skipSpaces(from: item.end)
        if isOnOwnLine(item.start), let afterNewline = consumeNewline(at: afterSpaces) {
            return [Edit(range: lineStart(of: item.start)..<afterNewline, text: "")]
        }
        return [Edit(range: item.start..<item.end, text: "")]
    }

    // MARK: Applying

    func applying(_ edits: [Edit]) -> String {
        var result = bytes
        for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            result.replaceSubrange(edit.range, with: Array(edit.text.utf8))
        }
        return String(decoding: result, as: UTF8.self)
    }

    // MARK: Line helpers

    private func lineStart(of offset: Int) -> Int {
        var index = offset
        while index > 0, bytes[index - 1] != 0x0A { index -= 1 }
        return index
    }

    private func lineIndent(at offset: Int) -> String {
        var index = lineStart(of: offset)
        var indent: [UInt8] = []
        while index < bytes.count, bytes[index] == 0x20 || bytes[index] == 0x09 {
            indent.append(bytes[index])
            index += 1
        }
        return String(decoding: indent, as: UTF8.self)
    }

    private func isOnOwnLine(_ offset: Int) -> Bool {
        bytes[lineStart(of: offset)..<offset].allSatisfy { $0 == 0x20 || $0 == 0x09 }
    }

    private func skipSpaces(from offset: Int) -> Int {
        var index = offset
        while index < bytes.count, bytes[index] == 0x20 || bytes[index] == 0x09 { index += 1 }
        return index
    }

    /// If a line break starts at `offset`, returns the offset just past it.
    private func consumeNewline(at offset: Int) -> Int? {
        if offset < bytes.count, bytes[offset] == 0x0A { return offset + 1 }
        if offset + 1 < bytes.count, bytes[offset] == 0x0D, bytes[offset + 1] == 0x0A { return offset + 2 }
        return nil
    }

    /// The offset of the line break that ends the line containing `offset`, if it comes
    /// before `limit` and no block comment starts on the way. A trailing `//` comment stays
    /// on its line.
    private func lineEnd(after offset: Int, before limit: Int) -> Int? {
        var index = offset
        while index < limit {
            if bytes[index] == 0x0A {
                return index > offset && bytes[index - 1] == 0x0D ? index - 1 : index
            }
            if bytes[index] == 0x2F, index + 1 < limit, bytes[index + 1] == 0x2A { return nil }
            index += 1
        }
        return nil
    }

    private static func containsCRLF(_ bytes: [UInt8]) -> Bool {
        var index = 0
        while index + 1 < bytes.count {
            if bytes[index] == 0x0D, bytes[index + 1] == 0x0A { return true }
            index += 1
        }
        return false
    }

    private static func inferIndentUnit(bytes: [UInt8], root: Node?) -> String {
        guard let root, case .object = root.kind else { return "  " }
        for item in root.items {
            var start = item.start
            while start > 0, bytes[start - 1] != 0x0A { start -= 1 }
            let prefix = bytes[start..<item.start]
            guard start != 0 || item.start == 0, !prefix.isEmpty,
                  prefix.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) else { continue }
            return String(decoding: prefix, as: UTF8.self)
        }
        return "  "
    }
}

// MARK: - Parser

/// A JSON parser that also accepts `//` and `/* */` comments and trailing commas, and
/// records byte spans instead of building values for re-serialization.
private struct Parser {
    let bytes: [UInt8]
    var index = 0
    private static let maximumDepth = 256

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func parseDocument() throws -> Node? {
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
        try skipTrivia()
        guard index < bytes.count else { return nil }
        let root = try parseValue(depth: 0)
        try skipTrivia()
        guard index == bytes.count else { throw failure(String(localized: "unexpected content after the top-level value")) }
        return root
    }

    private func failure(_ reason: String) -> ConfigEditRefusal {
        .unparseable(offset: index, reason: reason)
    }

    private var current: UInt8? { index < bytes.count ? bytes[index] : nil }

    private mutating func skipTrivia() throws {
        while let byte = current {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D:
                index += 1
            case 0x2F where index + 1 < bytes.count && bytes[index + 1] == 0x2F:
                while let next = current, next != 0x0A { index += 1 }
            case 0x2F where index + 1 < bytes.count && bytes[index + 1] == 0x2A:
                let start = index
                index += 2
                while true {
                    guard index + 1 < bytes.count else {
                        index = start
                        throw failure(String(localized: "unterminated block comment"))
                    }
                    if bytes[index] == 0x2A, bytes[index + 1] == 0x2F {
                        index += 2
                        break
                    }
                    index += 1
                }
            default:
                return
            }
        }
    }

    private mutating func parseValue(depth: Int) throws -> Node {
        guard depth < Self.maximumDepth else { throw failure(String(localized: "nesting is too deep")) }
        guard let byte = current else { throw failure("expected a value") }
        let start = index
        switch byte {
        case 0x7B: return try parseContainer(isObject: true, depth: depth)
        case 0x5B: return try parseContainer(isObject: false, depth: depth)
        case 0x22:
            let value = try parseString()
            return Node(kind: .string(value), start: start, end: index)
        case 0x74: try expectLiteral("true"); return Node(kind: .bool(true), start: start, end: index)
        case 0x66: try expectLiteral("false"); return Node(kind: .bool(false), start: start, end: index)
        case 0x6E: try expectLiteral("null"); return Node(kind: .null, start: start, end: index)
        case 0x2D, 0x30...0x39:
            try parseNumber()
            return Node(kind: .number, start: start, end: index)
        default:
            throw failure("expected a value")
        }
    }

    private mutating func parseContainer(isObject: Bool, depth: Int) throws -> Node {
        let start = index
        let closing: UInt8 = isObject ? 0x7D : 0x5D
        index += 1
        var items: [Item] = []
        try skipTrivia()
        while true {
            if current == closing {
                index += 1
                let kind: Node.Kind = isObject ? .object(items) : .array(items)
                return Node(kind: kind, start: start, end: index)
            }
            let itemStart = index
            var key: String?
            if isObject {
                guard current == 0x22 else { throw failure(String(localized: "expected a quoted key")) }
                key = try parseString()
                try skipTrivia()
                guard current == 0x3A else { throw failure("expected `:` after a key") }
                index += 1
                try skipTrivia()
            }
            let value = try parseValue(depth: depth + 1)
            try skipTrivia()
            var comma: Int?
            if current == 0x2C {
                comma = index
                index += 1
                try skipTrivia()
            } else if current != closing {
                throw failure(isObject ? "expected `,` or `}`" : "expected `,` or `]`")
            }
            items.append(Item(key: key, start: itemStart, node: value, comma: comma))
        }
    }

    private mutating func expectLiteral(_ literal: String) throws {
        let expected = Array(literal.utf8)
        guard index + expected.count <= bytes.count,
              Array(bytes[index..<index + expected.count]) == expected else {
            throw failure("expected `\(literal)`")
        }
        index += expected.count
    }

    private mutating func parseNumber() throws {
        if current == 0x2D { index += 1 }
        guard let first = current, (0x30...0x39).contains(first) else { throw failure(String(localized: "invalid number")) }
        while let byte = current, (0x30...0x39).contains(byte) { index += 1 }
        if current == 0x2E {
            index += 1
            guard let byte = current, (0x30...0x39).contains(byte) else { throw failure(String(localized: "invalid number")) }
            while let byte = current, (0x30...0x39).contains(byte) { index += 1 }
        }
        if current == 0x65 || current == 0x45 {
            index += 1
            if current == 0x2B || current == 0x2D { index += 1 }
            guard let byte = current, (0x30...0x39).contains(byte) else { throw failure(String(localized: "invalid number")) }
            while let byte = current, (0x30...0x39).contains(byte) { index += 1 }
        }
    }

    private mutating func parseString() throws -> String {
        let start = index
        index += 1
        var output: [UInt8] = []
        var pendingHighSurrogate: UInt32?

        func flushSurrogate() {
            if pendingHighSurrogate != nil {
                output.append(contentsOf: Array("\u{FFFD}".utf8))
                pendingHighSurrogate = nil
            }
        }

        while true {
            guard let byte = current else {
                index = start
                throw failure(String(localized: "unterminated string"))
            }
            switch byte {
            case 0x22:
                flushSurrogate()
                index += 1
                return String(decoding: output, as: UTF8.self)
            case 0x5C:
                index += 1
                guard let escape = current else { throw failure(String(localized: "unterminated escape")) }
                index += 1
                if escape == 0x75 {
                    guard index + 4 <= bytes.count,
                          let code = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16)
                    else { throw failure("invalid \\u escape") }
                    index += 4
                    if (0xD800...0xDBFF).contains(code) {
                        flushSurrogate()
                        pendingHighSurrogate = code
                        continue
                    }
                    var scalarValue = code
                    if (0xDC00...0xDFFF).contains(code), let high = pendingHighSurrogate {
                        scalarValue = 0x10000 + ((high - 0xD800) << 10) + (code - 0xDC00)
                        pendingHighSurrogate = nil
                    } else {
                        flushSurrogate()
                    }
                    let scalar = Unicode.Scalar(scalarValue) ?? "\u{FFFD}"
                    output.append(contentsOf: Array(String(Character(scalar)).utf8))
                    continue
                }
                flushSurrogate()
                switch escape {
                case 0x22: output.append(0x22)
                case 0x5C: output.append(0x5C)
                case 0x2F: output.append(0x2F)
                case 0x62: output.append(0x08)
                case 0x66: output.append(0x0C)
                case 0x6E: output.append(0x0A)
                case 0x72: output.append(0x0D)
                case 0x74: output.append(0x09)
                default:
                    index -= 1
                    throw failure(String(localized: "invalid escape"))
                }
            case 0x00..<0x20:
                throw failure(String(localized: "control character in string"))
            default:
                flushSurrogate()
                output.append(byte)
                index += 1
            }
        }
    }
}

// MARK: - File access

/// The bytes of a harness config file as they were when it was read.
/// Harnesses that read their config with a plain JSON parser (Claude Code 2.1.331, Pi 1.5.2):
/// one comment or trailing comma and the harness ignores the file. Such a file is refused,
/// never edited, because no edit would make the harness load it.
enum StrictJSON {
    enum Failure: Error, Equatable, LocalizedError {
        case notStrictJSON(harness: String)

        var errorDescription: String? {
            switch self {
            case let .notStrictJSON(harness):
                String(localized: "\(harness) cannot read this file: it is not plain JSON (comments or trailing commas). \(harness) ignores it until it is fixed.")
            }
        }
    }

    /// True when `JSON.parse(stripBom(text))` yields an object.
    static func isObject(_ text: String) -> Bool {
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        return (try? JSONSerialization.jsonObject(with: Data(body.utf8), options: [.fragmentsAllowed])) is [String: Any]
    }

    /// The snapshot text, or a throw when the harness could not parse it. Missing, empty and
    /// whitespace-only files pass: the editor creates `{}` for them.
    static func text(of snapshot: ConfigFileSnapshot, harness: String) throws -> String {
        let text = try snapshot.text
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        guard isObject(text) else { throw Failure.notStrictJSON(harness: harness) }
        return text
    }
}

struct ConfigFileSnapshot: Equatable, Sendable {
    /// The file the edit targets. Symlinks are resolved, so a dotfiles link stays a link.
    let url: URL
    /// `nil` when the file does not exist.
    let data: Data?

    /// The file's text. A missing file reads as empty text.
    var text: String {
        get throws {
            guard let data else { return "" }
            guard let text = String(data: data, encoding: .utf8) else {
                throw ConfigEditRefusal.unparseable(offset: 0, reason: String(localized: "the file is not UTF-8 text"))
            }
            return text
        }
    }
}

enum ConfigFileWriteError: Error, Equatable, LocalizedError {
    /// The file changed between the read and the write. Nothing was written.
    case changedSinceRead(URL)
    /// The path exists but is not a regular file.
    case notARegularFile(URL)

    var errorDescription: String? {
        switch self {
        case let .changedSinceRead(url):
            return String(localized: "\(url.path) changed while Skills Manager was editing it. Nothing was written.")
        case let .notARegularFile(url):
            return String(localized: "\(url.path) is not a regular file.")
        }
    }
}

/// Reads harness config files, backs up the original bytes and writes new text atomically.
struct ConfigFileWriter {
    /// Backups go to `<backupRoot>/<timestamp>/<file name>`.
    let backupRoot: URL
    var fileManager: FileManager = .default
    var now: () -> Date = Date.init

    static var defaultBackupRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".skills-manager/backups", isDirectory: true)
    }

    /// Resolves symlinks with `realpath(3)` on the deepest existing ancestor and appends the
    /// rest. A file gets the same path before and after it is created. Foundation's
    /// `resolvingSymlinksInPath` does not: it maps `/private/tmp` to `/tmp` only for paths
    /// that exist, so a ledger path recorded before `prepare()` created the file would no
    /// longer match.
    static func canonicalURL(_ url: URL) -> URL {
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while true {
            if let resolved = Darwin.realpath(existing.path, nil) {
                defer { free(resolved) }
                var result = URL(fileURLWithPath: String(cString: resolved))
                for component in missing.reversed() {
                    result.appendPathComponent(component)
                }
                return result
            }
            let parent = existing.deletingLastPathComponent()
            guard parent.path != existing.path else { return url.standardizedFileURL }
            missing.append(existing.lastPathComponent)
            existing = parent
        }
    }

    func read(_ url: URL) throws -> ConfigFileSnapshot {
        let target = Self.canonicalURL(url)
        var info = stat()
        guard Darwin.lstat(target.path, &info) == 0 else {
            if errno == ENOENT { return ConfigFileSnapshot(url: target, data: nil) }
            throw Self.posixError(errno)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw ConfigFileWriteError.notARegularFile(target) }
        return ConfigFileSnapshot(url: target, data: try Data(contentsOf: target))
    }

    /// Writes `text` over the file read as `snapshot`. Returns the backup's location, or
    /// `nil` when there was no original file or the text is unchanged.
    @discardableResult
    func write(_ text: String, replacing snapshot: ConfigFileSnapshot) throws -> URL? {
        let data = Data(text.utf8)
        guard data != snapshot.data else { return nil }
        guard try read(snapshot.url) == snapshot else {
            throw ConfigFileWriteError.changedSinceRead(snapshot.url)
        }
        let backup = try snapshot.data.map { try self.backup($0, of: snapshot.url) }
        try replace(snapshot, with: data)
        return backup
    }

    /// Backs up the file as it is now, before something other than this writer changes it
    /// (for example `claude plugin marketplace add`). Returns `nil` when there is no file.
    func backupCurrent(_ url: URL) throws -> URL? {
        let snapshot = try read(url)
        return try snapshot.data.map { try backup($0, of: snapshot.url) }
    }

    private func backup(_ data: Data, of url: URL) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"
        let directory = backupRoot.appendingPathComponent(formatter.string(from: now()), isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var destination = directory.appendingPathComponent(url.lastPathComponent)
        var counter = 1
        while fileManager.fileExists(atPath: destination.path) {
            counter += 1
            destination = directory.appendingPathComponent("\(url.lastPathComponent).\(counter)")
        }
        try data.write(to: destination, options: .withoutOverwriting)
        return destination
    }

    private func replace(_ snapshot: ConfigFileSnapshot, with data: Data) throws {
        let destination = snapshot.url
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

        var existing = stat()
        let mode: mode_t = Darwin.lstat(destination.path, &existing) == 0
            ? existing.st_mode & 0o777
            : 0o644
        let temporary = parent.appendingPathComponent(".skills-manager-config-\(UUID().uuidString).tmp")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard descriptor >= 0 else { throw Self.posixError(errno) }
        var removeTemporary = true
        defer {
            Darwin.close(descriptor)
            if removeTemporary { Darwin.unlink(temporary.path) }
        }
        try data.withUnsafeBytes { buffer in
            guard var address = buffer.baseAddress else { return }
            var remaining = buffer.count
            while remaining > 0 {
                let written = Darwin.write(descriptor, address, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw Self.posixError(errno)
                }
                remaining -= written
                address = address.advanced(by: written)
            }
        }
        guard Darwin.fsync(descriptor) == 0 else { throw Self.posixError(errno) }
        guard try read(destination) == snapshot else {
            throw ConfigFileWriteError.changedSinceRead(destination)
        }
        guard Darwin.rename(temporary.path, destination.path) == 0 else { throw Self.posixError(errno) }
        removeTemporary = false
        let directory = Darwin.open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if directory >= 0 {
            _ = Darwin.fsync(directory)
            Darwin.close(directory)
        }
    }

    private static func posixError(_ code: Int32) -> Error {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
