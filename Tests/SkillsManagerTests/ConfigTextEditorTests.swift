import Foundation
import Testing
@testable import SkillsManager

struct ConfigTextEditorTests {
    // MARK: - Real-world shapes (gate)

    private let claudeSettings = """
    {
      "$schema": "https://json.schemastore.org/claude-code-settings.json",
      "permissions": {
        "allow": [
          "Bash(ls:*)",
          "Bash(git status)"
        ],
        "deny": []
      },
      "enabledPlugins": {
        "superpowers@claude-plugins-official": true,
        "caveman@caveman": false
      },
      "model": "opus"
    }

    """

    private let piSettings = """
    {
    \t"defaultProvider": "anthropic",
    \t"packages": [
    \t\t"npm:@example/pi-tools",
    \t\t{
    \t\t\t"source": "git:github.com/example/pi-ext",
    \t\t\t"skills": []
    \t\t}
    \t],
    \t"theme": "dark"
    }

    """

    private let openCodeJSONC = """
    {
      "$schema": "https://opencode.ai/config.json",
      // Skills shared from elsewhere
      "skills": [
        "/Users/me/shared/skills", // team set
      ],
      /* Providers below are managed by hand. */
      "provider": {
        "anthropic": { "options": {} },
      },
    }

    """

    @Test
    func claudeEnableAndDisableRoundTrip() throws {
        let path = ["enabledPlugins", "sm-1a2b@skills-manager"]
        let enabled = try ConfigTextEditor.setBool(true, at: path, in: claudeSettings)
        #expect(enabled == """
        {
          "$schema": "https://json.schemastore.org/claude-code-settings.json",
          "permissions": {
            "allow": [
              "Bash(ls:*)",
              "Bash(git status)"
            ],
            "deny": []
          },
          "enabledPlugins": {
            "superpowers@claude-plugins-official": true,
            "caveman@caveman": false,
            "sm-1a2b@skills-manager": true
          },
          "model": "opus"
        }

        """)
        #expect(try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: enabled) == [
            "superpowers@claude-plugins-official": true,
            "caveman@caveman": false,
            "sm-1a2b@skills-manager": true,
        ])

        let disabled = try ConfigTextEditor.removeKey(at: path, in: enabled)
        #expect(disabled == claudeSettings)
    }

    @Test
    func claudeCreatesEnabledPluginsWhenMissing() throws {
        let text = """
        {
          "model": "opus"
        }
        """
        let result = try ConfigTextEditor.setBool(true, at: ["enabledPlugins", "sm-1a2b@skills-manager"], in: text)
        #expect(result == """
        {
          "model": "opus",
          "enabledPlugins": {
            "sm-1a2b@skills-manager": true
          }
        }
        """)
    }

    @Test
    func piPackageAppendKeepsTabsAndObjectEntries() throws {
        let package = "/Users/me/.skills-manager/collections/sm-1a2b"
        let added = try ConfigTextEditor.appendString(package, toArrayAt: ["packages"], in: piSettings)
        #expect(added == """
        {
        \t"defaultProvider": "anthropic",
        \t"packages": [
        \t\t"npm:@example/pi-tools",
        \t\t{
        \t\t\t"source": "git:github.com/example/pi-ext",
        \t\t\t"skills": []
        \t\t},
        \t\t"\(package)"
        \t],
        \t"theme": "dark"
        }

        """)
        #expect(try ConfigTextEditor.stringElements(at: ["packages"], in: added) == ["npm:@example/pi-tools", package])
        #expect(try ConfigTextEditor.removeString(package, fromArrayAt: ["packages"], in: added) == piSettings)
    }

    @Test
    func openCodeJSONCKeepsCommentsAndTrailingCommas() throws {
        let skills = "/Users/me/.skills-manager/collections/sm-1a2b/skills"
        let added = try ConfigTextEditor.appendString(skills, toArrayAt: ["skills"], in: openCodeJSONC)
        #expect(added == """
        {
          "$schema": "https://opencode.ai/config.json",
          // Skills shared from elsewhere
          "skills": [
            "/Users/me/shared/skills", // team set
            "\(skills)",
          ],
          /* Providers below are managed by hand. */
          "provider": {
            "anthropic": { "options": {} },
          },
        }

        """)
        #expect(try ConfigTextEditor.removeString(skills, fromArrayAt: ["skills"], in: added) == openCodeJSONC)
    }

    @Test
    func ampPathSetKeepsDottedKeyWhole() throws {
        let text = """
        {
          "amp.skills.path": "/a/skills",
          "amp.notifications.enabled": false
        }
        """
        let result = try ConfigTextEditor.setString("/a/skills:/b/skills", at: ["amp.skills.path"], in: text)
        #expect(result == """
        {
          "amp.skills.path": "/a/skills:/b/skills",
          "amp.notifications.enabled": false
        }
        """)
        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: result) == "/a/skills:/b/skills")
    }

    // MARK: - Arrays

    @Test
    func appendToEmptyArrays() throws {
        #expect(try ConfigTextEditor.appendString("a", toArrayAt: ["s"], in: #"{"s": []}"#) == #"{"s": ["a"]}"#)
        #expect(try ConfigTextEditor.appendString("a", toArrayAt: ["s"], in: "{\n  \"s\": [\n  ]\n}")
            == "{\n  \"s\": [\n    \"a\"\n  ]\n}")
    }

    @Test
    func appendToSingleLineArray() throws {
        #expect(try ConfigTextEditor.appendString("b", toArrayAt: ["s"], in: #"{"s": ["a"]}"#) == #"{"s": ["a", "b"]}"#)
        #expect(try ConfigTextEditor.appendString("b", toArrayAt: ["s"], in: #"{"s": ["a",]}"#) == #"{"s": ["a", "b",]}"#)
    }

    @Test
    func appendCreatesMissingArray() throws {
        #expect(try ConfigTextEditor.appendString("a", toArrayAt: ["s"], in: #"{"x": 1}"#) == #"{"x": 1, "s": ["a"]}"#)
    }

    @Test
    func removeFirstMiddleAndOnlyElements() throws {
        let text = "{\n  \"s\": [\n    \"a\",\n    \"b\",\n    \"c\"\n  ]\n}"
        #expect(try ConfigTextEditor.removeString("a", fromArrayAt: ["s"], in: text)
            == "{\n  \"s\": [\n    \"b\",\n    \"c\"\n  ]\n}")
        #expect(try ConfigTextEditor.removeString("b", fromArrayAt: ["s"], in: text)
            == "{\n  \"s\": [\n    \"a\",\n    \"c\"\n  ]\n}")
        #expect(try ConfigTextEditor.removeString("x", fromArrayAt: ["s"], in: #"{"s": ["x"]}"#) == #"{"s": []}"#)
    }

    @Test
    func removingTheLastElementKeepsTheCommentBeforeIt() throws {
        let text = "{\n  \"s\": [\n    \"a\", // keep me\n    \"b\"\n  ]\n}"
        #expect(try ConfigTextEditor.removeString("b", fromArrayAt: ["s"], in: text)
            == "{\n  \"s\": [\n    \"a\" // keep me\n  ]\n}")
        #expect(try ConfigTextEditor.removeString("b", fromArrayAt: ["s"], in: #"{"s": ["a", "b"]}"#)
            == #"{"s": ["a"]}"#)
        let crlf = "{\r\n  \"s\": [\r\n    \"a\",\r\n    \"b\"\r\n  ]\r\n}"
        #expect(try ConfigTextEditor.removeString("b", fromArrayAt: ["s"], in: crlf)
            == "{\r\n  \"s\": [\r\n    \"a\"\r\n  ]\r\n}")
    }

    @Test
    func removeEveryDuplicateString() throws {
        #expect(try ConfigTextEditor.removeString("a", fromArrayAt: ["s"], in: #"{"s": ["a", "b", "a"]}"#)
            == #"{"s": ["b"]}"#)
    }

    // MARK: - Idempotence

    @Test
    func repeatingAnEditChangesNothing() throws {
        let path = ["enabledPlugins", "sm-1a2b@skills-manager"]
        let once = try ConfigTextEditor.setBool(true, at: path, in: claudeSettings)
        #expect(try ConfigTextEditor.setBool(true, at: path, in: once) == once)

        let appended = try ConfigTextEditor.appendString("/x", toArrayAt: ["skills"], in: openCodeJSONC)
        #expect(try ConfigTextEditor.appendString("/x", toArrayAt: ["skills"], in: appended) == appended)

        #expect(try ConfigTextEditor.removeKey(at: ["missing", "key"], in: claudeSettings) == claudeSettings)
        #expect(try ConfigTextEditor.removeString("/absent", fromArrayAt: ["skills"], in: openCodeJSONC) == openCodeJSONC)
        #expect(try ConfigTextEditor.setString("opus", at: ["model"], in: claudeSettings) == claudeSettings)
    }

    // MARK: - Key removal

    @Test
    func removeKeyKeepsOrderOfOthers() throws {
        let text = "{\n  \"a\": 1,\n  \"b\": 2,\n  \"c\": 3\n}"
        #expect(try ConfigTextEditor.removeKey(at: ["a"], in: text) == "{\n  \"b\": 2,\n  \"c\": 3\n}")
        #expect(try ConfigTextEditor.removeKey(at: ["b"], in: text) == "{\n  \"a\": 1,\n  \"c\": 3\n}")
        #expect(try ConfigTextEditor.removeKey(at: ["c"], in: text) == "{\n  \"a\": 1,\n  \"b\": 2\n}")
    }

    @Test
    func removeLastNestedKeyLeavesEmptyObject() throws {
        let text = "{\n  \"enabledPlugins\": {\n    \"x@y\": true\n  }\n}"
        let removed = try ConfigTextEditor.removeKey(at: ["enabledPlugins", "x@y"], in: text)
        #expect(removed == "{\n  \"enabledPlugins\": {\n  }\n}")
        #expect(try ConfigTextEditor.setBool(true, at: ["enabledPlugins", "x@y"], in: removed) == text)
    }

    @Test
    func crlfFilesStayCRLF() throws {
        let text = "{\r\n  \"a\": [\r\n    \"x\"\r\n  ]\r\n}\r\n"
        let added = try ConfigTextEditor.appendString("y", toArrayAt: ["a"], in: text)
        #expect(added == "{\r\n  \"a\": [\r\n    \"x\",\r\n    \"y\"\r\n  ]\r\n}\r\n")
        #expect(try ConfigTextEditor.removeString("y", fromArrayAt: ["a"], in: added) == text)
    }

    // MARK: - Empty and missing files

    @Test
    func emptyTextCreatesObject() throws {
        #expect(try ConfigTextEditor.setBool(true, at: ["enabledPlugins", "x@y"], in: "")
            == "{\n  \"enabledPlugins\": {\n    \"x@y\": true\n  }\n}\n")
        #expect(try ConfigTextEditor.appendString("/p", toArrayAt: ["packages"], in: "  \n")
            == "{\n  \"packages\": [\"/p\"]\n}\n")
        #expect(try ConfigTextEditor.setString("v", at: ["k"], in: "{}") == "{\n  \"k\": \"v\"\n}")
    }

    @Test
    func readsOfMissingValuesAreNil() throws {
        #expect(try ConfigTextEditor.string(at: ["k"], in: "") == nil)
        #expect(try ConfigTextEditor.stringElements(at: ["k"], in: "{}") == nil)
        #expect(try ConfigTextEditor.boolMap(at: ["a", "b"], in: #"{"a": {}}"#) == nil)
    }

    @Test
    func stringsAreEscaped() throws {
        let value = "C:\\path \"quoted\"\n日本"
        let text = try ConfigTextEditor.setString(value, at: ["k"], in: "{}")
        #expect(try ConfigTextEditor.string(at: ["k"], in: text) == value)
        #expect(try ConfigTextEditor.string(at: ["k"], in: #"{"k": "\u00e9\ud83d\ude00"}"#) == "é😀")
    }

    // MARK: - Refusals

    @Test
    func duplicateKeysAreRefused() {
        let text = #"{"enabledPlugins": {"a": true}, "enabledPlugins": {}}"#
        #expect(throws: ConfigEditRefusal.ambiguousDuplicateKey(path: ["enabledPlugins"])) {
            try ConfigTextEditor.setBool(true, at: ["enabledPlugins", "b"], in: text)
        }
        #expect(throws: ConfigEditRefusal.ambiguousDuplicateKey(path: ["k", "a"])) {
            try ConfigTextEditor.boolMap(at: ["k"], in: #"{"k": {"a": true, "a": false}}"#)
        }
    }

    @Test
    func unexpectedTypesAreRefused() {
        #expect(throws: ConfigEditRefusal.unexpectedType(path: ["enabledPlugins"])) {
            try ConfigTextEditor.setBool(true, at: ["enabledPlugins", "x"], in: #"{"enabledPlugins": []}"#)
        }
        #expect(throws: ConfigEditRefusal.unexpectedType(path: ["packages"])) {
            try ConfigTextEditor.appendString("x", toArrayAt: ["packages"], in: #"{"packages": "x"}"#)
        }
        #expect(throws: ConfigEditRefusal.unexpectedType(path: ["k"])) {
            try ConfigTextEditor.setString("x", at: ["k"], in: #"{"k": 1}"#)
        }
        #expect(throws: ConfigEditRefusal.unexpectedType(path: [])) {
            try ConfigTextEditor.setString("x", at: ["k"], in: "[]")
        }
    }

    @Test(arguments: [
        "{",
        #"{"a": }"#,
        #"{"a": 1 "b": 2}"#,
        #"{a: 1}"#,
        #"{"a": 'x'}"#,
        #"{"a": 1} trailing"#,
        "{\"a\": 1 /* open comment }",
        #"{"a": "unterminated}"#,
        #"{"a": 01x}"#,
    ])
    func malformedInputIsRefused(text: String) {
        #expect {
            try ConfigTextEditor.setString("v", at: ["k"], in: text)
        } throws: { error in
            if case .unparseable = error as? ConfigEditRefusal { return true }
            return false
        }
    }
}

struct ConfigFileWriterTests {
    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("config-writer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return ConfigFileWriter.canonicalURL(url)
    }

    /// The ledger records `snapshot.url`. It must not change once the file is created,
    /// including under a symlinked parent such as `/tmp` → `/private/tmp`.
    @Test
    func snapshotPathIsStableBeforeAndAfterCreation() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let real = directory.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let file = link.appendingPathComponent(".claude/settings.json")

        let writer = ConfigFileWriter(backupRoot: directory.appendingPathComponent("backups"))
        let before = try writer.read(file)
        try FileManager.default.createDirectory(
            at: real.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: real.appendingPathComponent(".claude/settings.json"))
        let after = try writer.read(file)

        #expect(before.data == nil)
        #expect(before.url.path == after.url.path)
        #expect(after.url.path == real.appendingPathComponent(".claude/settings.json").path)
    }

    @Test
    func writeBacksUpOriginalAndKeepsMode() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("settings.json")
        try Data("{}\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

        let writer = ConfigFileWriter(backupRoot: directory.appendingPathComponent("backups"))
        let snapshot = try writer.read(file)
        let backup = try writer.write("{\"a\": 1}\n", replacing: snapshot)

        #expect(try String(contentsOf: file, encoding: .utf8) == "{\"a\": 1}\n")
        #expect(try String(contentsOf: #require(backup), encoding: .utf8) == "{}\n")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test
    func missingFileIsCreatedWithoutBackup() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("nested/opencode.json")
        let writer = ConfigFileWriter(backupRoot: directory.appendingPathComponent("backups"))

        let snapshot = try writer.read(file)
        #expect(snapshot.data == nil)
        #expect(try snapshot.text == "")
        #expect(try writer.write("{}\n", replacing: snapshot) == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "{}\n")
    }

    @Test
    func symlinkedConfigStaysALink() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let real = directory.appendingPathComponent("dotfiles/settings.json")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: real)
        let link = directory.appendingPathComponent("settings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        let writer = ConfigFileWriter(backupRoot: directory.appendingPathComponent("backups"))
        try writer.write("{\"a\": 1}", replacing: try writer.read(link))

        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
        #expect(try String(contentsOf: real, encoding: .utf8) == "{\"a\": 1}")
    }

    @Test
    func concurrentChangeIsNotOverwritten() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("settings.json")
        try Data("{}".utf8).write(to: file)
        let writer = ConfigFileWriter(backupRoot: directory.appendingPathComponent("backups"))
        let snapshot = try writer.read(file)
        try Data("{\"other\": true}".utf8).write(to: file)

        #expect(throws: ConfigFileWriteError.changedSinceRead(file)) {
            try writer.write("{\"a\": 1}", replacing: snapshot)
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "{\"other\": true}")
    }

    @Test
    func nonUTF8FileIsRefused() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("settings.json")
        try Data([0xFF, 0xFE, 0x00]).write(to: file)
        let snapshot = try ConfigFileWriter(backupRoot: directory).read(file)
        #expect(throws: ConfigEditRefusal.self) { try snapshot.text }
    }
}
