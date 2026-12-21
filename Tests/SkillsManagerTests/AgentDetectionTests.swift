import Foundation
import Testing
@testable import SkillsManager

struct AgentDetectionTests {
    @Test
    func openClawDoesNotClaimTheSharedAgentsDirectory() {
        let shared = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".agents/skills")
            .standardizedFileURL

        #expect(!OpenClawAdapter().skillsDirectories.map(\.standardizedFileURL).contains(shared))
    }

    @Test
    func duplicateScansOfTheSameFileMergeTheirAgents() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-detection-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let canonical = root.appendingPathComponent("canonical/example")
        let codexLink = root.appendingPathComponent("codex/example")
        let openClawLink = root.appendingPathComponent("openclaw/example")
        try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: true)
        try "---\nname: example\n---\n".write(
            to: canonical.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createDirectory(at: codexLink.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: openClawLink.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: codexLink, withDestinationURL: canonical)
        try FileManager.default.createSymbolicLink(at: openClawLink, withDestinationURL: canonical)

        let merged = SkillStore.mergeScannedSkills([
            scannedSkill(id: "universal:example", source: .local, directory: codexLink, agents: ["Codex"]),
            scannedSkill(id: "openclaw:example", source: .openClaw(root: "skills"), directory: openClawLink, agents: ["OpenClaw"]),
        ])

        #expect(merged.count == 1)
        #expect(merged.first?.source == .local)
        #expect(merged.first?.compatibleAgents == ["Codex", "OpenClaw"])
    }

    @Test
    func claudeRelativeSymlinkProducesAStandardizedSkillPath() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-relative-symlink-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }

        let canonical = home.appendingPathComponent(".agents/skills/research")
        let link = home.appendingPathComponent(".claude/skills/research")
        try createSkill(at: canonical)
        try FileManager.default.createDirectory(
            at: link.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: link.path,
            withDestinationPath: "../../.agents/skills/research"
        )

        let skill = try #require(try await ClaudeCodeAdapter(home: home).scanSkills().first)

        #expect(!skill.directoryPath.pathComponents.contains(".."))
        #expect(skill.directoryPath.standardizedFileURL.path == canonical.standardizedFileURL.path)
        #expect(!skill.filePath.pathComponents.contains(".."))
        #expect(
            skill.filePath.standardizedFileURL.path
                == canonical.appendingPathComponent("SKILL.md").standardizedFileURL.path
        )
    }

    @Test
    func sameIDAtDifferentPathsDoesNotMerge() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-id-collision-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let first = root.appendingPathComponent("first/example")
        let second = root.appendingPathComponent("second/example")
        try createSkill(at: first)
        try createSkill(at: second)

        let merged = SkillStore.mergeScannedSkills([
            scannedSkill(id: "same-id", source: .local, directory: first, agents: ["Codex"]),
            scannedSkill(id: "same-id", source: .openClaw(root: "workspace"), directory: second, agents: ["OpenClaw"]),
        ])

        #expect(merged.count == 2)
    }

    @Test
    func universalAdapterKeepsSameNamedSkillsAtDifferentPaths() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("universal-same-name-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        try createSkill(at: first.appendingPathComponent("example"))
        try createSkill(at: second.appendingPathComponent("example"))

        let adapter = UniversalAdapter(
            canonicalSkillsDirectory: root.appendingPathComponent("canonical"),
            sharedSkillsDirectories: [first, second],
            installedAgents: [],
            importedPaths: [:]
        )
        let skills = try await adapter.scanSkills()

        #expect(skills.count == 2)
        #expect(Set(skills.map(\.id)).count == 2)
    }

    @Test
    func openClawRootsProduceDistinctIDs() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openclaw-roots-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let first = root.appendingPathComponent("first/skills")
        let second = root.appendingPathComponent("second/skills")
        try createSkill(at: first.appendingPathComponent("example"))
        try createSkill(at: second.appendingPathComponent("example"))

        let adapter = OpenClawAdapter(roots: [
            .init(id: "first", url: first),
            .init(id: "second", url: second),
        ])
        let skills = try await adapter.scanSkills()

        #expect(skills.count == 2)
        #expect(Set(skills.map(\.id)) == ["openclaw:first:example", "openclaw:second:example"])
    }

    @Test
    func universalAdapterAlwaysIncludesTheSharedAgentsDirectory() {
        let shared = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".agents/skills")
            .standardizedFileURL

        #expect(UniversalAdapter().skillsDirectories.map(\.standardizedFileURL).contains(shared))
    }

    @Test
    func externalSkillsAreNotMarkedCanonical() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("external-skill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let canonical = root.appendingPathComponent("canonical")
        let external = root.appendingPathComponent("external")
        try createSkill(at: external.appendingPathComponent("example"))

        let adapter = UniversalAdapter(
            canonicalSkillsDirectory: canonical,
            sharedSkillsDirectories: [external],
            installedAgents: [],
            importedPaths: [:]
        )
        let skill = try #require(try await adapter.scanSkills().first)

        #expect(skill.canonicalPath == nil)
        #expect(skill.compatibleAgents.isEmpty)
    }

    @Test
    func unmountedLibrarySkillDoesNotInflateSidebarAgentCount() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-unmounted-agents-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let canonical = root.appendingPathComponent("canonical")
        let library = root.appendingPathComponent("library/skills")
        try createSkill(at: library.appendingPathComponent("new-from-discover"))
        try "1\n".write(
            to: library.appendingPathComponent("new-from-discover/\(SymlinkInstaller.managedMarkerName)"),
            atomically: true,
            encoding: .utf8
        )

        let claude = try #require(AgentRegistry.agent(id: "claude-code"))
        let antigravity = try #require(AgentRegistry.agent(id: "antigravity"))
        let adapter = UniversalAdapter(
            canonicalSkillsDirectory: canonical,
            librarySkillsDirectory: library,
            sharedSkillsDirectories: [canonical],
            installedAgents: [],
            importedPaths: [:]
        )
        let skills = try await adapter.scanSkills()
        let unmounted = try #require(skills.first)

        #expect(unmounted.compatibleAgents.isEmpty)
        #expect(
            SidebarView.resolvedAgentNames(
                skills: skills,
                detectedAgents: [claude, antigravity]
            ) == ["Antigravity", "Claude Code"]
        )
    }

    @Test
    func canonicalSkillsAreMarkedCanonical() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("canonical-skill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try SymlinkInstaller.install(
            content: "---\nname: example\n---\n",
            skillName: "example",
            agentIDs: [],
            canonicalSkillsDirectory: root,
            importedPaths: [:]
        )

        let adapter = UniversalAdapter(
            canonicalSkillsDirectory: root,
            sharedSkillsDirectories: [root],
            installedAgents: [],
            importedPaths: [:]
        )
        let skill = try #require(try await adapter.scanSkills().first)

        #expect(skill.canonicalPath?.standardizedFileURL.path == root.appendingPathComponent("example").standardizedFileURL.path)
    }

    @Test
    func unmarkedCanonicalSkillIsReadOnly() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("unmarked-canonical-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try createSkill(at: root.appendingPathComponent("example"))

        let adapter = UniversalAdapter(
            canonicalSkillsDirectory: root,
            sharedSkillsDirectories: [root],
            installedAgents: [],
            importedPaths: [:]
        )
        let skill = try #require(try await adapter.scanSkills().first)

        #expect(skill.canonicalPath == nil)
        #expect(skill.compatibleAgents.isEmpty)
    }

    @MainActor
    @Test
    func uninstallDoesNotHideOrDeleteAnExternalSkill() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("external-uninstall-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try createSkill(at: root)

        let skill = scannedSkill(id: "external", source: .local, directory: root, agents: ["OpenCode"])
        let store = SkillStore()
        store.skills = [skill]

        await store.removeSkillFromLibrary(skill)

        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("SKILL.md").path))
        #expect(store.skills.contains(where: { $0.id == skill.id }))
        #expect(store.errorMessage != nil)
    }

    @MainActor
    @Test
    func externalSkillCanBeMovedToTrash() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("external-trash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try createSkill(at: root)

        let skill = scannedSkill(id: "external", source: .local, directory: root, agents: ["OpenCode"])
        let store = SkillStore()
        store.skills = [skill]
        var trashedURL: URL?

        await store.moveSkillToTrash(skill) { url in
            trashedURL = url
            try FileManager.default.removeItem(at: url)
        }

        #expect(trashedURL?.standardizedFileURL.path == root.standardizedFileURL.path)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(!store.skills.contains(where: { $0.id == skill.id }))
        #expect(store.errorMessage == nil)
    }

    @Test
    func projectAndSymlinkedSkillsUseRecoverableTrashRemoval() {
        let project = scannedSkill(
            id: "project",
            source: .projectLocal(projectURL: URL(fileURLWithPath: "/tmp/project")),
            directory: URL(fileURLWithPath: "/tmp/project/.agents/skills/example"),
            agents: []
        )
        let symlinked = scannedSkill(
            id: "symlinked",
            source: .symlinked,
            directory: URL(fileURLWithPath: "/tmp/shared/example"),
            agents: []
        )

        #expect(project.canMoveToTrash)
        #expect(symlinked.canMoveToTrash)
    }

    @MainActor
    @Test
    func movingLooseSkillToTrashKeepsItsSharedDirectory() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("loose-skill-trash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let skillFile = root.appendingPathComponent("example.md")
        let siblingFile = root.appendingPathComponent("keep.md")
        try "---\nname: example\n---\n".write(to: skillFile, atomically: true, encoding: .utf8)
        try "keep".write(to: siblingFile, atomically: true, encoding: .utf8)

        var skill = scannedSkill(id: "external", source: .local, directory: root, agents: ["Claude Code"])
        skill.filePath = skillFile
        let store = SkillStore()
        store.skills = [skill]
        var trashedURL: URL?

        await store.moveSkillToTrash(skill) { url in
            trashedURL = url
            try FileManager.default.removeItem(at: url)
        }

        #expect(trashedURL?.standardizedFileURL.path == skillFile.standardizedFileURL.path)
        #expect(FileManager.default.fileExists(atPath: root.path))
        #expect(FileManager.default.fileExists(atPath: siblingFile.path))
    }

    @Test
    func openCodeCanBeImportedAndDetectedFromItsCLI() throws {
        let missing = AgentRegistry.missingInstallTargets(
            importedPaths: [:],
            fileExists: { _ in false },
            executableExists: { _ in false }
        )
        #expect(missing.contains(where: { $0.id == "opencode" }))

        let installed = AgentRegistry.installedInstallTargets(
            importedPaths: [:],
            fileExists: { _ in false },
            executableExists: { $0 == "opencode" }
        )
        #expect(installed.contains(where: { $0.id == "opencode" }))

        let opencode = try #require(AgentRegistry.agent(id: "opencode"))
        #expect(opencode.cliCommands == ["opencode"])

        let importedPath = "/tmp/custom-opencode-skills"
        #expect(
            AgentRegistry.resolvedSkillsDir(
                for: opencode,
                importedPaths: ["opencode": importedPath]
            ).path == importedPath
        )
    }

    @Test
    func openCodeDetectionUsesTheConfiguredXDGDirectory() throws {
        let opencode = try #require(AgentRegistry.agent(id: "opencode"))
        let expected = AgentRegistry.xdgConfig.appendingPathComponent("opencode").path

        #expect(opencode.detectPath == expected)
        #expect(opencode.detectPath.hasPrefix("/"))
        #expect(AgentRegistry.resolvedDetectPath(for: opencode, importedPaths: [:]) == expected)
    }

    @Test
    func xdgDirectoryUsesInjectedEnvironment() {
        let home = URL(fileURLWithPath: "/tmp/home")

        #expect(
            AgentRegistry.xdgConfigDirectory(
                environment: ["XDG_CONFIG_HOME": "/tmp/custom-xdg"],
                home: home
            ).path == "/tmp/custom-xdg"
        )
        #expect(AgentRegistry.xdgConfigDirectory(environment: [:], home: home).path == "/tmp/home/.config")
        #expect(
            AgentRegistry.xdgConfigDirectory(
                environment: ["XDG_CONFIG_HOME": "relative-config"],
                home: home
            ).path == "/tmp/home/.config"
        )
    }
}

private func createSkill(at directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try "---\nname: example\n---\n".write(
        to: directory.appendingPathComponent("SKILL.md"),
        atomically: true,
        encoding: .utf8
    )
}

private func scannedSkill(
    id: String,
    source: SkillSource,
    directory: URL,
    agents: [String]
) -> Skill {
    Skill(
        id: id,
        name: "example",
        displayName: "Example",
        baseDescription: "",
        baseDescriptionLocale: "en",
        localizedDescription: nil,
        source: source,
        version: nil,
        filePath: directory.appendingPathComponent("SKILL.md"),
        directoryPath: directory,
        compatibleAgents: agents,
        tags: [],
        markdownContent: "",
        frontmatter: [:]
    )
}
