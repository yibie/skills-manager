import Foundation
import Testing
@testable import SkillsManager

struct LibraryRootTests {

    // MARK: - Registry

    @Test
    func libraryPathsLiveUnderSkillsManagerHome() {
        let home = URL(fileURLWithPath: "/Users/example")
        #expect(AgentRegistry.librarySkillsDir(home: home).path == "/Users/example/.skills-manager/library/skills")
        #expect(AgentRegistry.collectionsRoot(home: home).path == "/Users/example/.skills-manager/collections")
    }

    // MARK: - Scanning

    @Test
    func libraryEntryIsManagedWithItsLibraryPathAsCanonical() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeManagedSkill(in: fixture.library, name: "alpha")

        let skill = try #require(try await fixture.adapter().scanSkills().first)

        #expect(skill.id == "universal:alpha")
        #expect(skill.storeRoot == .library)
        #expect(skill.canonicalPath?.standardizedFileURL == fixture.library.appendingPathComponent("alpha").standardizedFileURL)
        #expect(skill.directoryPath.standardizedFileURL == fixture.library.appendingPathComponent("alpha").standardizedFileURL)
    }

    @Test
    func canonicalEntryKeepsCanonicalRoot() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeManagedSkill(in: fixture.canonical, name: "beta")

        let skill = try #require(try await fixture.adapter().scanSkills().first)

        #expect(skill.id == "universal:beta")
        #expect(skill.storeRoot == .canonical)
    }

    @Test
    func unmarkedLibraryDirectoryIsNotManaged() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeSkill(at: fixture.library.appendingPathComponent("loose"))

        let skill = try #require(try await fixture.adapter().scanSkills().first)

        #expect(skill.storeRoot == nil)
        #expect(skill.canonicalPath == nil)
    }

    @Test
    func sameNameInBothRootsGivesDistinctIDsAndLibraryKeepsShortID() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeManagedSkill(in: fixture.library, name: "dup")
        try fixture.makeManagedSkill(in: fixture.canonical, name: "dup")

        let skills = try await fixture.adapter().scanSkills()

        #expect(skills.count == 2)
        #expect(Set(skills.map(\.id)).count == 2)
        let library = try #require(skills.first { $0.storeRoot == .library })
        #expect(library.id == "universal:dup")
    }

    @Test
    func canonicalLinkIntoLibraryIsOneLibrarySkill() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeManagedSkill(in: fixture.library, name: "linked")
        try FileManager.default.createDirectory(at: fixture.canonical, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: fixture.canonical.appendingPathComponent("linked"),
            withDestinationURL: fixture.library.appendingPathComponent("linked")
        )

        let skills = try await fixture.adapter().scanSkills()

        #expect(skills.count == 1)
        #expect(skills.first?.storeRoot == .library)
    }

    @Test
    func collectionsDirectoryIsNeverScanned() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeManagedSkill(in: fixture.library, name: "member")
        let collectionSkills = fixture.root.appendingPathComponent(".skills-manager/collections/sm-abc/skills")
        try FileManager.default.createDirectory(at: collectionSkills, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: collectionSkills.appendingPathComponent("member"),
            withDestinationURL: fixture.library.appendingPathComponent("member")
        )

        let skills = try await fixture.adapter().scanSkills()

        #expect(skills.count == 1)
    }

    @Test
    func skillsManagerMarketplaceCacheEntriesAreHidden() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let cache = fixture.root.appendingPathComponent(".claude/plugins/cache")
        try fixture.makeSkill(at: cache.appendingPathComponent("\(AgentRegistry.skillsManagerMarketplaceName)/sm-abc/1.0.0/skills/hidden"))
        try fixture.makeSkill(at: cache.appendingPathComponent("other-market/tool/1.0.0/skills/shown"))

        let skills = try await ClaudeCodeAdapter(home: fixture.root).scanSkills()

        #expect(skills.map(\.name) == ["shown"])
    }

    @Test
    func mergeKeepsStoreRootWithCanonicalPath() {
        let directory = URL(fileURLWithPath: "/tmp/lib/skills/merge-me")
        var managed = Self.skill(name: "merge-me", directory: directory)
        managed.canonicalPath = directory
        managed.storeRoot = .library
        let plain = Self.skill(name: "merge-me", directory: directory)

        let merged = SkillStore.mergeScannedSkills([plain, managed])

        #expect(merged.count == 1)
        #expect(merged.first?.storeRoot == .library)
    }

    // MARK: - Install roots

    @Test
    func newInstallTargetsLibrary() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let root = SkillLifecycleService.installRoot(
            forSkillNamed: "fresh",
            canonicalSkillsDirectory: fixture.canonical,
            librarySkillsDirectory: fixture.library
        )

        #expect(root == fixture.library)
    }

    @Test
    func existingCanonicalInstallStaysInCanonical() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeManagedSkill(in: fixture.canonical, name: "legacy")

        let root = SkillLifecycleService.installRoot(
            forSkillNamed: "legacy",
            canonicalSkillsDirectory: fixture.canonical,
            librarySkillsDirectory: fixture.library
        )

        #expect(root == fixture.canonical)
    }

    @Test
    func canonicalBackLinkIntoLibraryResolvesToLibrary() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeManagedSkill(in: fixture.library, name: "imported")
        try FileManager.default.createDirectory(at: fixture.canonical, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: fixture.canonical.appendingPathComponent("imported"),
            withDestinationURL: fixture.library.appendingPathComponent("imported")
        )

        let root = SkillLifecycleService.installRoot(
            forSkillNamed: "imported",
            canonicalSkillsDirectory: fixture.canonical,
            librarySkillsDirectory: fixture.library
        )

        #expect(root == fixture.library)
    }

    @Test
    func discoverInstallOfNameAlreadyInLibraryStaysInLibrary() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeManagedSkill(in: fixture.library, name: "both")
        try fixture.makeManagedSkill(in: fixture.canonical, name: "both")

        let root = SkillLifecycleService.installRoot(
            forSkillNamed: "both",
            canonicalSkillsDirectory: fixture.canonical,
            librarySkillsDirectory: fixture.library
        )

        #expect(root == fixture.library)
    }

    @Test
    func updatingCanonicalCopyShadowedByLibraryIsRefused() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeManagedSkill(in: fixture.library, name: "both")
        try fixture.makeManagedSkill(in: fixture.canonical, name: "both")
        let installs = InstallCounter()
        let service = SkillLifecycleService(
            home: fixture.root,
            canonicalSkillsDirectory: fixture.canonical,
            librarySkillsDirectory: fixture.library,
            environment: [:],
            installNative: { _, _, _ in installs.increment() }
        )
        var canonicalSkill = try #require(
            try await fixture.adapter().scanSkills().first { $0.storeRoot == .canonical }
        )
        canonicalSkill.provenance = SkillProvenance(
            provider: .skillsManager,
            sourceURL: URL(string: "https://github.com/example/repo"),
            skillID: "both"
        )

        await #expect(throws: SkillLifecycleError.self) {
            try await service.update(canonicalSkill, agentIDs: ["no-such-agent"], appendLog: { _ in })
        }
        #expect(installs.count == 0)
    }

    @Test
    func withoutLibraryEverythingStaysInCanonical() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        let root = SkillLifecycleService.installRoot(
            forSkillNamed: "fresh",
            canonicalSkillsDirectory: fixture.canonical,
            librarySkillsDirectory: nil
        )

        #expect(root == fixture.canonical)
    }

    @Test
    func installOfLocalSkillLandsInLibrary() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = fixture.root.appendingPathComponent("elsewhere/local-one")
        try fixture.makeSkill(at: source)
        let service = SkillLifecycleService(
            home: fixture.root,
            canonicalSkillsDirectory: fixture.canonical,
            librarySkillsDirectory: fixture.library,
            environment: [:]
        )

        // An unknown agent ID creates no agent link, so the test never touches the real home.
        try await service.install(
            Self.skill(name: "local-one", directory: source),
            agentIDs: ["no-such-agent"],
            appendLog: { _ in }
        )

        let installed = fixture.library.appendingPathComponent("local-one")
        #expect(SymlinkInstaller.isManagedCanonicalDirectory(installed))
        #expect(!FileManager.default.fileExists(atPath: fixture.canonical.appendingPathComponent("local-one").path))
    }

    @Test
    func removingCanonicalSkillLeavesLibrarySkillOfSameName() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeManagedSkill(in: fixture.library, name: "dup")
        try fixture.makeManagedSkill(in: fixture.canonical, name: "dup")
        let service = SkillLifecycleService(
            home: fixture.root,
            canonicalSkillsDirectory: fixture.canonical,
            librarySkillsDirectory: fixture.library,
            environment: [:]
        )
        let canonicalSkill = try #require(
            try await fixture.adapter().scanSkills().first { $0.storeRoot == .canonical }
        )

        try await service.removeFromLibrary(service.annotate([canonicalSkill])[0], appendLog: { _ in })

        #expect(!FileManager.default.fileExists(atPath: fixture.canonical.appendingPathComponent("dup").path))
        #expect(FileManager.default.fileExists(atPath: fixture.library.appendingPathComponent("dup/SKILL.md").path))
    }

    // MARK: - Mount

    @Test
    func librarySkillMountLinksToLibraryPath() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.makeManagedSkill(in: fixture.library, name: "mounted")
        let skill = try #require(try await fixture.adapter().scanSkills().first)
        let agentDir = fixture.root.appendingPathComponent("agent/skills")

        let report = try ActivationService.mount(
            skills: [skill],
            agentSkillsDir: agentDir,
            canonicalDir: fixture.canonical
        )

        #expect(report.changed == [skill.id])
        let destination = try FileManager.default.destinationOfSymbolicLink(
            atPath: agentDir.appendingPathComponent("mounted").path
        )
        #expect(URL(fileURLWithPath: destination).standardizedFileURL
            == fixture.library.appendingPathComponent("mounted").standardizedFileURL)
        #expect(!FileManager.default.fileExists(atPath: fixture.canonical.appendingPathComponent("mounted").path))
    }

    // MARK: - Helpers

    private static func skill(name: String, directory: URL) -> Skill {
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
            markdownContent: "---\nname: \(name)\n---\n",
            frontmatter: [:]
        )
    }

    private struct Fixture {
        let root: URL
        let canonical: URL
        let library: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("library-root-\(UUID().uuidString)")
                .resolvingSymlinksInPath()
            canonical = root.appendingPathComponent(".config/agents/skills")
            library = AgentRegistry.librarySkillsDir(home: root)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func adapter() -> UniversalAdapter {
            UniversalAdapter(
                canonicalSkillsDirectory: canonical,
                librarySkillsDirectory: library,
                sharedSkillsDirectories: [canonical],
                installedAgents: [],
                importedPaths: [:]
            )
        }

        func makeSkill(at directory: URL) throws {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try "---\nname: \(directory.lastPathComponent)\n---\nBody\n".write(
                to: directory.appendingPathComponent("SKILL.md"),
                atomically: true,
                encoding: .utf8
            )
        }

        func makeManagedSkill(in root: URL, name: String) throws {
            let directory = root.appendingPathComponent(name)
            try makeSkill(at: directory)
            try "1\n".write(
                to: directory.appendingPathComponent(SymlinkInstaller.managedMarkerName),
                atomically: true,
                encoding: .utf8
            )
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }
}

private final class InstallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }

    func increment() { lock.withLock { value += 1 } }
}
