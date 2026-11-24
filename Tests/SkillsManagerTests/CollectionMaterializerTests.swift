import Foundation
import Testing
@testable import SkillsManager

struct CollectionMaterializerTests {

    // MARK: - Slug

    @Test
    func defaultSlugIsShortIDPrefix() {
        let id = UUID(uuidString: "AB12CD34-0000-0000-0000-000000000000")!
        #expect(CollectionSlug.unique(for: id, taken: []) == "sm-ab12cd34")
    }

    @Test
    func slugCollisionExtendsThePrefix() {
        let id = UUID(uuidString: "AB12CD34-5600-0000-0000-000000000000")!
        #expect(CollectionSlug.unique(for: id, taken: ["sm-ab12cd34"]) == "sm-ab12cd345")
        #expect(CollectionSlug.unique(for: id, taken: ["sm-ab12cd34", "sm-ab12cd345"]) == "sm-ab12cd3456")
    }

    @Test
    func assignMissingFillsOnlyEmptySlugsWithoutCollisions() {
        let first = CollectionRecord(id: UUID(uuidString: "AB12CD34-1111-0000-0000-000000000000")!, name: "A")
        let second = CollectionRecord(id: UUID(uuidString: "AB12CD34-2222-0000-0000-000000000000")!, name: "B")
        let kept = CollectionRecord(name: "C", slug: "sm-keepme")

        let changed = CollectionSlug.assignMissing([second, kept, first])

        #expect(changed == 2)
        #expect(first.slug == "sm-ab12cd34")
        #expect(second.slug == "sm-ab12cd342")
        #expect(kept.slug == "sm-keepme")
        #expect(CollectionSlug.assignMissing([first, second, kept]) == 0)
    }

    @Test
    func slugValidation() {
        #expect(CollectionSlug.isValid("sm-ab12cd34"))
        #expect(CollectionSlug.isValid("sm-a-b"))
        #expect(!CollectionSlug.isValid("sm-"))
        #expect(!CollectionSlug.isValid("SM-abc"))
        #expect(!CollectionSlug.isValid("sm-../x"))
        #expect(!CollectionSlug.isValid("sm-AB"))
        #expect(!CollectionSlug.isValid("sm-" + String(repeating: "a", count: 41)))
    }

    @Test
    func invalidSlugWritesNothing() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        #expect(throws: MaterializerError.invalidSlug("sm-../escape")) {
            try fixture.materializer.materialize(slug: "sm-../escape", name: "Bad", members: [])
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.materializer.collectionsDirectory.path))
    }

    // MARK: - Manifests

    @Test
    func manifestsAndMarketplaceContent() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")

        try fixture.materializer.materialize(slug: "sm-c1", name: "Writing", members: [alpha])

        let directory = fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1")
        let plugin = try fixture.jsonObject(directory.appendingPathComponent(".claude-plugin/plugin.json"))
        #expect(plugin["name"] as? String == "sm-c1")
        #expect(plugin["version"] as? String == CollectionMaterializer.pluginVersion)
        #expect(plugin["description"] as? String == "Writing")
        #expect((plugin["metadata"] as? [String: Any])?["managed-by"] as? String == "skills-manager")

        let package = try fixture.jsonObject(directory.appendingPathComponent("package.json"))
        #expect(package["name"] as? String == "sm-c1")
        #expect((package["pi"] as? [String: Any])?["skills"] as? [String] == ["./skills"])
        #expect((package["skillsManager"] as? [String: Any])?["managed"] as? Bool == true)

        let marketplace = try fixture.jsonObject(fixture.materializer.marketplaceFile)
        #expect(marketplace["name"] as? String == AgentRegistry.skillsManagerMarketplaceName)
        let plugins = try #require(marketplace["plugins"] as? [[String: Any]])
        #expect(plugins.count == 1)
        #expect(plugins[0]["name"] as? String == "sm-c1")
        #expect(plugins[0]["source"] as? String == "./collections/sm-c1")
        #expect(plugins[0]["description"] as? String == "Writing")
    }

    @Test
    func marketplaceListsEveryManagedCollectionSorted() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.materializer.materialize(slug: "sm-b", name: "B", members: [])
        try fixture.materializer.materialize(slug: "sm-a", name: "A", members: [])
        // An unmanaged directory never enters the marketplace.
        try FileManager.default.createDirectory(
            at: fixture.materializer.collectionsDirectory.appendingPathComponent("sm-foreign"),
            withIntermediateDirectories: true
        )
        try fixture.materializer.writeMarketplace()

        let marketplace = try fixture.jsonObject(fixture.materializer.marketplaceFile)
        let names = (marketplace["plugins"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        #expect(names == ["sm-a", "sm-b"])
    }

    @Test
    func renameChangesDescriptionButNotDirectory() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")
        try fixture.materializer.materialize(slug: "sm-c1", name: "Old", members: [alpha])

        try fixture.materializer.materialize(slug: "sm-c1", name: "New", members: [alpha])

        let directory = fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1")
        let plugin = try fixture.jsonObject(directory.appendingPathComponent(".claude-plugin/plugin.json"))
        #expect(plugin["name"] as? String == "sm-c1")
        #expect(plugin["description"] as? String == "New")
        let entries = try FileManager.default.contentsOfDirectory(atPath: fixture.materializer.collectionsDirectory.path)
        #expect(entries == ["sm-c1"])
    }

    @Test
    func unchangedMaterializeDoesNotRewriteFiles() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")
        try fixture.materializer.materialize(slug: "sm-c1", name: "Same", members: [alpha])
        let plugin = fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1/.claude-plugin/plugin.json")
        let past = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: plugin.path)

        let report = try fixture.materializer.materialize(slug: "sm-c1", name: "Same", members: [alpha])

        #expect(report.added.isEmpty && report.removed.isEmpty)
        #expect(report.unchanged == ["alpha"])
        let modified = try FileManager.default.attributesOfItem(atPath: plugin.path)[.modificationDate] as? Date
        #expect(modified == past)
    }

    // MARK: - Member links

    @Test
    func memberLinksAreRelativeIntoTheLibrary() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")

        let report = try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [alpha])

        #expect(report.added == ["alpha"])
        let link = fixture.skillsDirectory("sm-c1").appendingPathComponent("alpha")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "../../../library/skills/alpha")
        #expect(FileManager.default.fileExists(atPath: link.appendingPathComponent("SKILL.md").path))
    }

    @Test
    func memberAddAndRemoveOnlyChangeLinks() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")
        let beta = try fixture.librarySkill("beta")
        try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [alpha])

        let added = try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [alpha, beta])
        #expect(added.added == ["beta"])
        #expect(added.unchanged == ["alpha"])

        let removed = try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [beta])
        #expect(removed.removed == ["alpha"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.skillsDirectory("sm-c1").path) == ["beta"])
        // The library itself is never touched.
        #expect(FileManager.default.fileExists(atPath: fixture.library.appendingPathComponent("alpha/SKILL.md").path))
    }

    @Test
    func danglingOwnedLinkIsRemoved() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")
        try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [alpha])
        try FileManager.default.removeItem(at: fixture.library.appendingPathComponent("alpha"))

        let report = try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [])

        #expect(report.removed == ["alpha"])
    }

    @Test
    func outsideLibraryMemberIsRefused() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let outside = fixture.root.appendingPathComponent("canonical/gamma")
        try fixture.makeSkill(at: outside)
        var gamma = Fixture.skill(name: "gamma", directory: outside)
        gamma.canonicalPath = outside
        let unmanaged = Fixture.skill(name: "delta", directory: fixture.root.appendingPathComponent("loose/delta"))

        let report = try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [gamma, unmanaged])

        #expect(report.added.isEmpty)
        #expect(Set(report.refused.map(\.reason)) == [.outsideLibrary])
        #expect(report.refused.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.skillsDirectory("sm-c1").path).isEmpty)
    }

    @Test
    func sameLinkNameWithDifferentSourcesSkipsBoth() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let first = try fixture.librarySkill("My Skill", directoryName: "my-skill")
        let second = try fixture.librarySkill("my skill", directoryName: "my-skill-2")

        let report = try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [first, second])

        #expect(report.added.isEmpty)
        #expect(report.refused.count == 2)
        #expect(report.refused.allSatisfy { $0.reason == .nameCollision })
    }

    @Test
    func foreignEntriesAreNeverTouched() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")
        let skills = fixture.skillsDirectory("sm-c1")
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        // A real directory under a member's name, and a link pointing somewhere else.
        try FileManager.default.createDirectory(at: skills.appendingPathComponent("alpha"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: skills.appendingPathComponent("other").path, withDestinationPath: "/tmp")

        let report = try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [alpha])

        #expect(report.foreignEntries == ["alpha", "other"])
        #expect(report.refused == [.init(skillID: alpha.persistenceID, linkName: "alpha", reason: .occupiedByForeignEntry)])
        #expect(report.removed.isEmpty && report.added.isEmpty)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: skills.appendingPathComponent("other").path) == "/tmp")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: skills.appendingPathComponent("alpha").path)) == nil)
    }

    @Test
    func finderMetadataIsNotAForeignEntry() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")
        let skills = fixture.skillsDirectory("sm-c1")
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        try Data().write(to: skills.appendingPathComponent(".DS_Store"))

        let report = try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [alpha])

        #expect(report.foreignEntries.isEmpty)
        #expect(report.added == ["alpha"])
    }

    @Test
    func caseVariantForeignEntryIsRefusedNotFailed() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")
        let skills = fixture.skillsDirectory("sm-c1")
        try FileManager.default.createDirectory(at: skills.appendingPathComponent("Alpha"), withIntermediateDirectories: true)

        let report = try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [alpha])

        #expect(report.foreignEntries == ["Alpha"])
        #expect(report.refused == [.init(skillID: alpha.persistenceID, linkName: "alpha", reason: .occupiedByForeignEntry)])
        #expect(report.failed.isEmpty)
    }

    @Test
    func failedLinkStepStillLeavesARemovableCollection() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")
        let skills = fixture.skillsDirectory("sm-c1")
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: skills.path)

        let report = try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [alpha])

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: skills.path)
        #expect(report.failed == ["alpha"])
        let directory = fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1")
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("package.json").path))
        let marketplace = try fixture.jsonObject(fixture.materializer.marketplaceFile)
        #expect((marketplace["plugins"] as? [Any])?.count == 1)
        #expect(try fixture.materializer.removeCollection(slug: "sm-c1") == .removed)
    }

    // MARK: - Remove

    @Test
    func removeDeletesFinderMetadataWithTheCollection() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")
        try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [alpha])
        let directory = fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1")
        try Data().write(to: directory.appendingPathComponent(".DS_Store"))
        try Data().write(to: directory.appendingPathComponent("skills/.DS_Store"))

        #expect(try fixture.materializer.removeCollection(slug: "sm-c1") == .removed)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test
    func removeDeletesManagedDirectoryAndMarketplaceEntry() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")
        try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [alpha])

        #expect(try fixture.materializer.removeCollection(slug: "sm-c1") == .removed)

        #expect(!FileManager.default.fileExists(atPath: fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1").path))
        #expect(FileManager.default.fileExists(atPath: fixture.library.appendingPathComponent("alpha/SKILL.md").path))
        let marketplace = try fixture.jsonObject(fixture.materializer.marketplaceFile)
        #expect((marketplace["plugins"] as? [Any])?.isEmpty == true)
        #expect(try fixture.materializer.removeCollection(slug: "sm-c1") == .absent)
    }

    @Test
    func removeRefusesDirectoryWithUserContent() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.materializer.materialize(slug: "sm-c1", name: "C", members: [])
        let directory = fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1")
        try "note".write(to: directory.appendingPathComponent("NOTES.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("skills/real"),
            withIntermediateDirectories: true
        )

        let result = try fixture.materializer.removeCollection(slug: "sm-c1")

        #expect(result == .refused(.unexpectedEntries(["NOTES.md"])))
        #expect(FileManager.default.fileExists(atPath: directory.path))
    }

    @Test
    func removeRefusesUnmanagedDirectory() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let directory = fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        #expect(try fixture.materializer.removeCollection(slug: "sm-c1") == .refused(.notManaged))
        #expect(FileManager.default.fileExists(atPath: directory.path))
    }

    // MARK: - Helpers

    private struct Fixture {
        let root: URL
        let materializer: CollectionMaterializer
        var library: URL { materializer.librarySkillsDirectory }

        init() throws {
            let base = FileManager.default.temporaryDirectory
                .appendingPathComponent("materializer-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            root = base.resolvingSymlinksInPath()
            materializer = CollectionMaterializer(root: root.appendingPathComponent(".skills-manager"))
        }

        func skillsDirectory(_ slug: String) -> URL {
            materializer.collectionsDirectory.appendingPathComponent("\(slug)/skills")
        }

        func makeSkill(at directory: URL) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try "---\nname: \(directory.lastPathComponent)\n---\n".write(
                to: directory.appendingPathComponent("SKILL.md"),
                atomically: true,
                encoding: .utf8
            )
        }

        func librarySkill(_ name: String, directoryName: String? = nil) throws -> Skill {
            let directory = library.appendingPathComponent(directoryName ?? name)
            try makeSkill(at: directory)
            var skill = Self.skill(name: name, directory: directory)
            skill.canonicalPath = directory
            skill.storeRoot = .library
            return skill
        }

        static func skill(name: String, directory: URL) -> Skill {
            Skill(
                id: "universal:\(directory.path)",
                name: name,
                displayName: name,
                baseDescription: "",
                baseDescriptionLocale: "en",
                localizedDescription: nil,
                source: .local,
                version: nil,
                filePath: directory.appendingPathComponent("SKILL.md"),
                directoryPath: directory,
                compatibleAgents: ["Universal"],
                tags: [],
                markdownContent: "",
                frontmatter: [:]
            )
        }

        func jsonObject(_ url: URL) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }
}
