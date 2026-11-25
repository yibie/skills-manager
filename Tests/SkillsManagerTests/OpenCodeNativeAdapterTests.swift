import Foundation
import Testing
@testable import SkillsManager

struct OpenCodeNativeAdapterTests {
    private let collection = NativeCollectionRef(
        id: UUID(uuidString: "0C0C0C0C-0000-0000-0000-000000000007")!,
        slug: "sm-0c0c0c0c",
        name: "Writing"
    )

    // MARK: - Global enable

    @Test
    func enableKeepsCommentsAndTrailingCommasOutsideTheEdit() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let original = "{\n  // my theme\n  \"theme\": \"dark\",\n  \"skills\": [\n    \"/opt/shared-skills\",\n  ],\n}\n"
        try fixture.write("opencode.json", original)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let result = try fixture.adapter.execute(change)

        let value = fixture.adapter.skillsPath(slug: collection.slug)
        #expect(value.hasSuffix("/collections/sm-0c0c0c0c/skills"))
        let text = try fixture.read("opencode.json")
        #expect(text.hasPrefix("{\n  // my theme\n  \"theme\": \"dark\",\n  \"skills\": [\n    \"/opt/shared-skills\","))
        #expect(try ConfigTextEditor.stringElements(at: ["skills"], in: text) == ["/opt/shared-skills", value])
        #expect(result.insertedEntries.map(\.writtenValue) == [value])
        #expect(result.insertedEntries.first?.keyPath == ["skills"])
        #expect(result.insertedEntries.first?.filePath == fixture.url("opencode.json").path)
        #expect(result.backups.count == 1)

        // Disable restores the original bytes.
        let disable = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: result.insertedEntries)
        let removed = try fixture.adapter.execute(disable)
        #expect(removed.deletedEntryIDs == result.insertedEntries.map(\.id))
        #expect(try fixture.read("opencode.json") == original)
    }

    @Test
    func enableCreatesOpencodeJSONWhenNoFileExists() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        _ = try fixture.adapter.execute(change)

        let text = try fixture.read("opencode.json")
        #expect(try ConfigTextEditor.stringElements(at: ["skills"], in: text) == [fixture.adapter.skillsPath(slug: collection.slug)])
        #expect(!FileManager.default.fileExists(atPath: fixture.url("opencode.jsonc").path))
    }

    @Test
    func enableWritesTheJSONCFileWhenItIsTheOnlyOne() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        try fixture.write("opencode.jsonc", "{\n  /* mine */\n  \"model\": \"x\"\n}\n")

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let result = try fixture.adapter.execute(change)

        #expect(!FileManager.default.fileExists(atPath: fixture.url("opencode.json").path))
        let text = try fixture.read("opencode.jsonc")
        #expect(text.contains("/* mine */"))
        #expect(try ConfigTextEditor.stringElements(at: ["skills"], in: text) == [fixture.adapter.skillsPath(slug: collection.slug)])
        #expect(result.insertedEntries.first?.filePath == fixture.url("opencode.jsonc").path)
    }

    @Test
    func enableRefusesWhenOpenCodeIsNotSetUp() throws {
        let fixture = try OpenCodeFixture(createConfigDirectory: false)
        defer { fixture.remove() }

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case let .configNotEditable(_, reason, manualEntry) = change.refusal else {
            Issue.record("expected configNotEditable, got \(String(describing: change.refusal))")
            return
        }
        #expect(reason.contains("not set up"))
        #expect(manualEntry.contains(fixture.adapter.skillsPath(slug: collection.slug)))
        #expect(!FileManager.default.fileExists(atPath: fixture.configDirectory.path))
    }

    @Test
    func enableAppendsToTheDeprecatedPathsForm() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        try fixture.write("opencode.json", "{\n  \"skills\": {\n    \"paths\": [\"/opt/a\"],\n    \"urls\": []\n  }\n}\n")

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let result = try fixture.adapter.execute(change)

        let text = try fixture.read("opencode.json")
        let value = fixture.adapter.skillsPath(slug: collection.slug)
        #expect(try ConfigTextEditor.stringElements(at: ["skills", "paths"], in: text) == ["/opt/a", value])
        #expect(result.insertedEntries.first?.keyPath == ["skills", "paths"])
        #expect(change.notes.contains { $0.contains("deprecated") })

        let observation = fixture.adapter.observe(scope: .global, ledger: result.insertedEntries)
        #expect(observation.isEnabled(slug: collection.slug))
        #expect(observation.unowned.isEmpty)

        let disable = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: result.insertedEntries)
        _ = try fixture.adapter.execute(disable)
        #expect(try ConfigTextEditor.stringElements(at: ["skills", "paths"], in: try fixture.read("opencode.json")) == ["/opt/a"])
    }

    @Test
    func mixedFormsAcrossTheTwoFilesAreNotAConflict() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let other = NativeCollectionRef(id: UUID(), slug: "sm-22222222", name: "Other")
        try fixture.write("opencode.json", "{\"skills\": [\"/opt/a\"]}\n")
        try fixture.write("opencode.jsonc", "{\"skills\": {\"paths\": [\"\(fixture.adapter.skillsPath(slug: other.slug))\"]}}\n")

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let result = try fixture.adapter.execute(change)

        #expect(change.refusal == nil)
        #expect(result.insertedEntries.first?.filePath == fixture.url("opencode.json").path)
        #expect(result.insertedEntries.first?.keyPath == ["skills"])
        let observation = fixture.adapter.observe(scope: .global, ledger: result.insertedEntries)
        #expect(Set(observation.entries.map(\.slug)) == [collection.slug, other.slug])
    }

    @Test
    func enableRefusesASkillsValueOfAnotherType() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let original = "{\"skills\": \"/opt/a\"}\n"
        try fixture.write("opencode.json", original)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case .configNotEditable = change.refusal else {
            Issue.record("expected configNotEditable, got \(String(describing: change.refusal))")
            return
        }
        #expect(change.edits.isEmpty)
        #expect(try fixture.read("opencode.json") == original)
    }

    @Test
    func enableRefusesAMalformedFile() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let original = "{\"skills\": [\"/opt/a\"\n"
        try fixture.write("opencode.json", original)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case .configNotEditable = change.refusal else {
            Issue.record("expected configNotEditable, got \(String(describing: change.refusal))")
            return
        }
        #expect(try fixture.read("opencode.json") == original)
        #expect(fixture.adapter.observe(scope: .global, ledger: []).unreadableReason != nil)
    }

    @Test
    func enableAddsNoDuplicateWhenTheOtherFileListsThePath() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let value = fixture.adapter.skillsPath(slug: collection.slug)
        try fixture.write("opencode.json", "{}\n")
        try fixture.write("opencode.jsonc", "{\"skills\": [\"\(value)\"]}\n")

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case let .unownedEntry(file, _) = change.refusal else {
            Issue.record("expected unownedEntry, got \(String(describing: change.refusal))")
            return
        }
        #expect(file == fixture.url("opencode.jsonc").path)
        #expect(change.edits.isEmpty)
        #expect(change.ledgerInserts.isEmpty)
    }

    @Test
    func enableTreatsTildeAndCollectionDirectoryFormsAsTheUsers() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        try fixture.write("opencode.json", "{\"skills\": [\"~/.skills-manager/collections/sm-0c0c0c0c/\"]}\n")

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case .unownedEntry = change.refusal else {
            Issue.record("expected unownedEntry, got \(String(describing: change.refusal))")
            return
        }
        let observation = fixture.adapter.observe(scope: .global, ledger: [])
        #expect(observation.isEnabled(slug: collection.slug))
        #expect(observation.unowned.map(\.slug) == [collection.slug])
    }

    @Test
    func reEnableAfterTheEntryVanishedReusesTheLedgerRow() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let first = try fixture.adapter.execute(try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: []))
        try fixture.write("opencode.json", "{\"skills\": []}\n")

        let again = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: first.insertedEntries)

        #expect(again.refusal == nil)
        #expect(again.edits.count == 1)
        #expect(again.ledgerInserts.isEmpty)
    }

    @Test
    func repeatedEnableIsANoOp() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let first = try fixture.adapter.execute(try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: []))

        let again = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: first.insertedEntries)

        #expect(again.isNoOp)
    }

    // MARK: - Disable

    @Test
    func disableFollowsTheLedgerFileAfterASecondFileAppears() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        try fixture.write("opencode.jsonc", "{\n  // mine\n}\n")
        let enabled = try fixture.adapter.execute(try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: []))
        try fixture.write("opencode.json", "{\"model\": \"x\"}\n")

        let disable = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: enabled.insertedEntries)
        _ = try fixture.adapter.execute(disable)

        #expect(disable.edits.map(\.snapshot.url.lastPathComponent) == ["opencode.jsonc"])
        #expect(try ConfigTextEditor.stringElements(at: ["skills"], in: try fixture.read("opencode.jsonc")) == [])
        #expect(try fixture.read("opencode.json") == "{\"model\": \"x\"}\n")
    }

    @Test
    func disableNeverRemovesAnUnownedEntry() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let value = fixture.adapter.skillsPath(slug: collection.slug)
        let original = "{\"skills\": [\"\(value)\"]}\n"
        try fixture.write("opencode.json", original)

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [])

        guard case .unownedEntry = change.refusal else {
            Issue.record("expected unownedEntry, got \(String(describing: change.refusal))")
            return
        }
        #expect(try fixture.read("opencode.json") == original)
    }

    @Test
    func disableReportsAnEntryRewrittenToAnotherForm() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let enabled = try fixture.adapter.execute(try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: []))
        try fixture.write("opencode.json", "{\"skills\": [\"~/.skills-manager/collections/sm-0c0c0c0c/skills\"]}\n")

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: enabled.insertedEntries)

        guard case .changedExternally = change.refusal else {
            Issue.record("expected changedExternally, got \(String(describing: change.refusal))")
            return
        }
        #expect(change.ledgerDeletes.isEmpty)
    }

    @Test
    func disableOfAVanishedEntryOnlyDeletesTheLedgerRow() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let enabled = try fixture.adapter.execute(try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: []))
        try fixture.write("opencode.json", "{}\n")

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: enabled.insertedEntries)

        #expect(change.refusal == nil)
        #expect(change.edits.isEmpty)
        #expect(change.ledgerDeletes == enabled.insertedEntries.map(\.id))
    }

    // MARK: - Project and observe

    @Test
    func projectEnableWritesTheProjectFile() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let scope = NativeConfigScope.project(id: UUID(), root: fixture.project)

        let result = try fixture.adapter.execute(try fixture.adapter.plan(.enable, collection: collection, scope: scope, ledger: []))

        let url = fixture.project.appendingPathComponent("opencode.json")
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(try ConfigTextEditor.stringElements(at: ["skills"], in: text) == [fixture.adapter.skillsPath(slug: collection.slug)])
        #expect(result.insertedEntries.first?.scope == "project")
        #expect(!FileManager.default.fileExists(atPath: fixture.url("opencode.json").path))
    }

    @Test
    func observeSeesAncestorAndDotOpencodeFiles() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let other = NativeCollectionRef(id: UUID(), slug: "sm-11111111", name: "Other")
        let ancestor = fixture.project.deletingLastPathComponent().appendingPathComponent("opencode.jsonc")
        try "{\n  // workspace\n  \"skills\": [\"\(fixture.adapter.skillsPath(slug: collection.slug))\",],\n}\n"
            .write(to: ancestor, atomically: true, encoding: .utf8)
        let dot = fixture.project.appendingPathComponent(".opencode/opencode.json")
        try FileManager.default.createDirectory(at: dot.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{\"skills\": {\"paths\": [\"\(fixture.adapter.skillsPath(slug: other.slug))\"]}}\n"
            .write(to: dot, atomically: true, encoding: .utf8)

        let observation = fixture.adapter.observe(scope: .project(id: UUID(), root: fixture.project), ledger: [])

        #expect(Set(observation.entries.map(\.slug)) == [collection.slug, other.slug])
        #expect(observation.unreadableReason == nil)
        // The global scope does not see project files.
        #expect(fixture.adapter.observe(scope: .global, ledger: []).entries.isEmpty)
    }

    @Test
    func projectObserveCountsAGlobalLedgerRowAsOwned() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let enabled = try fixture.adapter.execute(try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: []))

        let observation = fixture.adapter.observe(scope: .project(id: UUID(), root: fixture.project), ledger: enabled.insertedEntries)

        #expect(observation.isEnabled(slug: collection.slug))
        #expect(observation.unowned.isEmpty)
    }

    @Test
    func observeKeepsReadableFilesWhenOneIsMalformed() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        try fixture.write("opencode.json", "{\"skills\": [\"\(fixture.adapter.skillsPath(slug: collection.slug))\"]}\n")
        try fixture.write("opencode.jsonc", "{ broken\n")

        let observation = fixture.adapter.observe(scope: .global, ledger: [])

        #expect(observation.isEnabled(slug: collection.slug))
        #expect(observation.unreadableReason?.contains("opencode.jsonc") == true)
    }

    @Test
    func observeReadsTheEnvironmentConfigFile() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }
        let extra = fixture.home.appendingPathComponent("custom-opencode.json")
        try "{\"skills\": [\"\(fixture.adapter.skillsPath(slug: collection.slug))\"]}\n"
            .write(to: extra, atomically: true, encoding: .utf8)
        let adapter = OpenCodeNativeAdapter(
            home: fixture.home,
            configDirectory: fixture.configDirectory,
            collectionsDirectory: fixture.collections,
            backupRoot: fixture.home.appendingPathComponent(".skills-manager/backups"),
            environmentConfigFile: extra
        )

        #expect(adapter.observe(scope: .global, ledger: []).isEnabled(slug: collection.slug))
    }

    @Test
    func entriesThatCannotBeResolvedNeverMatch() throws {
        let fixture = try OpenCodeFixture()
        defer { fixture.remove() }

        #expect(fixture.adapter.canonicalPath("relative/sm-0c0c0c0c/skills") == nil)
        #expect(fixture.adapter.canonicalPath("https://example.com/.well-known/skills/") == nil)
        #expect(fixture.adapter.canonicalPath("{env:SKILLS}/x") == nil)
        #expect(fixture.adapter.collectionSlug(fixture.collections.path) == nil)
        #expect(fixture.adapter.collectionSlug(fixture.adapter.skillsPath(slug: collection.slug)) == collection.slug)
    }
}

struct OpenCodeFixture {
    let home: URL
    let configDirectory: URL
    let collections: URL
    let adapter: OpenCodeNativeAdapter
    var project: URL { home.appendingPathComponent("work/project") }

    init(createConfigDirectory: Bool = true) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("opencode-native-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        home = ConfigFileWriter.canonicalURL(base)
        configDirectory = home.appendingPathComponent(".config/opencode")
        collections = home.appendingPathComponent(".skills-manager/collections")
        try FileManager.default.createDirectory(at: collections, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("work/project"), withIntermediateDirectories: true)
        if createConfigDirectory {
            try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        }
        adapter = OpenCodeNativeAdapter(
            home: home,
            configDirectory: configDirectory,
            collectionsDirectory: collections,
            backupRoot: home.appendingPathComponent(".skills-manager/backups")
        )
    }

    func url(_ name: String) -> URL { configDirectory.appendingPathComponent(name) }

    func write(_ name: String, _ text: String) throws {
        try text.write(to: url(name), atomically: true, encoding: .utf8)
    }

    func read(_ name: String) throws -> String {
        try String(contentsOf: url(name), encoding: .utf8)
    }

    func remove() {
        try? FileManager.default.removeItem(at: home)
    }
}
