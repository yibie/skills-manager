import Foundation
import SwiftData
import Testing
@testable import SkillsManager

private struct InjectedLegacyMigrationFailure: Error {}

@MainActor
private final class LegacyMountMigrationFixture {
    let root: URL
    let home: URL
    let library: URL
    let project: URL
    let context: ModelContext
    let compatibility: ProjectBindingCompatibility
    let validatedVersion: InstalledReaderVersion

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("legacy-mount-migration-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        library = root.appendingPathComponent("library")
        project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let schema = SkillsManagerSchema.current
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        context = ModelContext(container)
        compatibility = try ProjectBindingCompatibility.loadBundled()
        validatedVersion = .detected(
            rawOutput: "codex-cli 0.147.0",
            version: try #require(SemanticReaderVersion.parse(from: "0.147.0"))
        )
    }

    var legacyRoot: URL { home.appendingPathComponent(".codex/skills") }
    var officialRoot: URL { home.appendingPathComponent(".agents/skills") }
    var switchedCodexPaths: [String: String] { ["codex": officialRoot.path] }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    func skill(name: String, leaf: String? = nil) throws -> Skill {
        let leaf = leaf ?? SymlinkInstaller.sanitize(name)
        let canonical = library.appendingPathComponent(leaf)
        try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: true)
        try "# \(name)".write(
            to: canonical.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        let origin = root.appendingPathComponent("origin/\(leaf)")
        return Skill(
            id: "local:\(leaf)",
            name: name,
            displayName: name,
            baseDescription: "",
            baseDescriptionLocale: "en",
            localizedDescription: nil,
            source: .local,
            version: nil,
            filePath: origin.appendingPathComponent("SKILL.md"),
            directoryPath: origin,
            canonicalPath: canonical,
            compatibleAgents: [],
            tags: [],
            markdownContent: "",
            frontmatter: [:]
        )
    }

    func collection(
        skills: [Skill],
        mountedAgentIDs: [String] = ["codex"]
    ) throws -> CollectionRecord {
        let collection = CollectionRecord(
            name: "Migration",
            memberSkillIDs: skills.map(\.persistenceID),
            mountedAgentIDs: mountedAgentIDs
        )
        context.insert(collection)
        try context.save()
        return collection
    }

    func installLegacyLink(for skill: Skill) throws -> URL {
        try FileManager.default.createDirectory(at: legacyRoot, withIntermediateDirectories: true)
        let link = legacyRoot.appendingPathComponent(SymlinkInstaller.sanitize(skill.name))
        try FileManager.default.createSymbolicLink(
            atPath: link.path,
            withDestinationPath: try #require(skill.canonicalPath).path
        )
        return link
    }

    func installOfficialLink(for skill: Skill) throws -> URL {
        try FileManager.default.createDirectory(at: officialRoot, withIntermediateDirectories: true)
        let link = officialRoot.appendingPathComponent(SymlinkInstaller.sanitize(skill.name))
        try FileManager.default.createSymbolicLink(
            atPath: link.path,
            withDestinationPath: try #require(skill.canonicalPath).path
        )
        return link
    }

    func addProjectBinding(
        collection: CollectionRecord,
        destinationID: String = "agents-project-skills"
    ) throws -> BoundProjectRecord {
        let snapshot = try BoundProjectSupport.inspectNewRoot(at: project).get()
        let record = snapshot.makeRecord(manageGitExclude: false)
        context.insert(record)
        context.insert(ProjectCollectionBindingRecord(
            projectID: record.id,
            collectionID: collection.id,
            destinationIDs: [destinationID]
        ))
        try context.save()
        return record
    }
}

@MainActor
struct LegacyMountMigrationTests {
    @Test
    func comparesCompleteReaderSetsAndNeverDeletesDuringCreate() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        _ = try fixture.collection(skills: [skill])
        let legacyLink = try fixture.installLegacyLink(for: skill)

        let preview = try LegacyMountMigrationService.preview(
            phase: .createOfficialLinks,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true
        )

        #expect(preview.linksToCreate.map(\.linkName) == ["review"])
        #expect(preview.legacyLinksToRemove.isEmpty)
        #expect(preview.readerImpact.willBecomeDiscoverableBy.isEmpty)
        #expect(preview.readerImpact.mayStopBeingDiscoverableBy.isEmpty)
        #expect(preview.readerImpact.mayCreateDuplicateDiscoveryIn.map(\.reader.displayName) == [
            "Codex CLI", "Cursor", "Warp",
        ])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: legacyLink.path)
            == skill.canonicalPath?.path)
    }

    @Test
    func phaseZeroGateBlocksMigrationWithoutMutatingEitherRoot() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        _ = try fixture.collection(skills: [skill])
        _ = try fixture.installLegacyLink(for: skill)

        let preview = try LegacyMountMigrationService.preview(
            phase: .createOfficialLinks,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion
        )

        #expect(!preview.releaseGateSatisfied)
        #expect(preview.linksToCreate.isEmpty)
        #expect(preview.preservedLegacyLinks.map(\.reason) == [.releaseGateBlocked])
        #expect(ProjectBindingDiskSnapshot.inspectObject(
            at: fixture.officialRoot.appendingPathComponent("review"),
            fileManager: .default
        ) == .missing)
    }

    @Test
    func createIsIdempotentAndLeavesEveryLegacyLinkInPlace() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        _ = try fixture.collection(skills: [skill])
        let legacyLink = try fixture.installLegacyLink(for: skill)
        let preview = try LegacyMountMigrationService.preview(
            phase: .createOfficialLinks,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true
        )

        let first = LegacyMountMigrationService.execute(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true
        )
        let second = LegacyMountMigrationService.execute(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true
        )

        #expect(first.changed == [fixture.officialRoot.appendingPathComponent("review").path])
        #expect(second.alreadySatisfied == [fixture.officialRoot.appendingPathComponent("review").path])
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: legacyLink, fileManager: .default)
            == .symbolicLink(rawTargetPath: skill.canonicalPath!.path))
    }

    @Test
    func cleanupIsSeparateRevalidatedAndIdempotent() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        _ = try fixture.collection(skills: [skill])
        let legacyLink = try fixture.installLegacyLink(for: skill)
        _ = try fixture.installOfficialLink(for: skill)
        let preview = try LegacyMountMigrationService.preview(
            phase: .cleanupLegacyLinks,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true
        )
        #expect(preview.legacyLinksToRemove.map(\.legacyLinkPath) == [legacyLink.path])

        let first = LegacyMountMigrationService.execute(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true
        )
        let second = LegacyMountMigrationService.execute(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true
        )

        #expect(first.changed == [legacyLink.path])
        #expect(second.alreadySatisfied == [legacyLink.path])
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: legacyLink, fileManager: .default) == .missing)
    }

    @Test
    func unknownReaderVersionAlwaysPreservesTheLegacyLink() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        _ = try fixture.collection(skills: [skill])
        let legacyLink = try fixture.installLegacyLink(for: skill)
        _ = try fixture.installOfficialLink(for: skill)
        let unknownVersion = try #require(SemanticReaderVersion.parse(from: "0.146.0"))

        let preview = try LegacyMountMigrationService.preview(
            phase: .cleanupLegacyLinks,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: .detected(rawOutput: "0.146.0", version: unknownVersion),
            releaseGateOverride: true
        )

        #expect(preview.legacyLinksToRemove.isEmpty)
        #expect(!preview.readerImpact.cleanupAuthorized)
        #expect(preview.readerImpact.unknown.map(\.reader.displayName) == ["Codex CLI"])
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: legacyLink, fileManager: .default)
            == .symbolicLink(rawTargetPath: skill.canonicalPath!.path))
    }

    @Test
    func sharedLegacyDestinationIntentBlocksCleanup() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        _ = try fixture.collection(skills: [skill], mountedAgentIDs: ["codex", "cursor"])
        _ = try fixture.installLegacyLink(for: skill)
        _ = try fixture.installOfficialLink(for: skill)
        var imported = fixture.switchedCodexPaths
        imported["cursor"] = fixture.legacyRoot.path

        let preview = try LegacyMountMigrationService.preview(
            phase: .cleanupLegacyLinks,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: imported,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true
        )

        #expect(preview.legacyLinksToRemove.isEmpty)
        #expect(preview.preservedLegacyLinks.map(\.reason) == [.referencedAtLegacyDestination])
    }

    @Test
    func partialOfficialConflictDoesNotBlockIndependentCreate() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let first = try fixture.skill(name: "First")
        let second = try fixture.skill(name: "Second")
        _ = try fixture.collection(skills: [first, second])
        _ = try fixture.installLegacyLink(for: first)
        _ = try fixture.installLegacyLink(for: second)
        try FileManager.default.createDirectory(
            at: fixture.officialRoot.appendingPathComponent("second"),
            withIntermediateDirectories: true
        )

        let preview = try LegacyMountMigrationService.preview(
            phase: .createOfficialLinks,
            modelContext: fixture.context,
            skills: [first, second],
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true
        )

        #expect(preview.linksToCreate.map(\.linkName) == ["first"])
        #expect(preview.conflicts.contains { $0.linkPath?.hasSuffix("/second") == true })
        #expect(preview.legacyLinksToRemove.isEmpty)
    }

    @Test
    func postCreateFailureCompensatesOnlyTheNewOfficialLink() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        _ = try fixture.collection(skills: [skill])
        let legacyLink = try fixture.installLegacyLink(for: skill)
        let preview = try LegacyMountMigrationService.preview(
            phase: .createOfficialLinks,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true
        )

        let report = LegacyMountMigrationService.execute(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true,
            hooks: LegacyMountMigrationHooks(afterCreate: { _ in
                throw InjectedLegacyMigrationFailure()
            })
        )

        #expect(report.compensated == [fixture.officialRoot.appendingPathComponent("review").path])
        #expect(ProjectBindingDiskSnapshot.inspectObject(
            at: fixture.officialRoot.appendingPathComponent("review"),
            fileManager: .default
        ) == .missing)
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: legacyLink, fileManager: .default)
            == .symbolicLink(rawTargetPath: skill.canonicalPath!.path))
    }

    @Test
    func executionFailureRetainsTheUnderlyingPerItemError() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        _ = try fixture.collection(skills: [skill])
        _ = try fixture.installLegacyLink(for: skill)
        let preview = try LegacyMountMigrationService.preview(
            phase: .createOfficialLinks,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true
        )

        let report = LegacyMountMigrationService.execute(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            homeURL: fixture.home,
            canonicalLibraryURL: fixture.library,
            importedPaths: fixture.switchedCodexPaths,
            installedReaderVersion: fixture.validatedVersion,
            releaseGateOverride: true,
            hooks: LegacyMountMigrationHooks(beforeMutation: { _ in
                throw InjectedLegacyMigrationFailure()
            })
        )

        guard case let .executionFailed(message) = try #require(report.skipped.first).reason else {
            Issue.record("Expected a retained execution failure")
            return
        }
        #expect(!message.isEmpty)
    }

    @Test
    func bindingPreviewComputesReaderOutcomeFromTheActualGlobalScope() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        let collection = try fixture.collection(skills: [skill], mountedAgentIDs: [])
        let projectRecord = try fixture.addProjectBinding(collection: collection)
        let existingBinding = try #require(
            fixture.context.fetch(FetchDescriptor<ProjectCollectionBindingRecord>()).first
        )
        fixture.context.delete(existingBinding)
        try fixture.context.save()
        _ = try fixture.installOfficialLink(for: skill)
        let intent = ProjectBindingIntentSnapshot(
            id: UUID(),
            projectID: projectRecord.id,
            collectionID: collection.id,
            destinationIDs: ["agents-project-skills"]
        )

        let preview = try ProjectBindingService.bindingConfirmationPreview(
            intent: intent,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.library,
            homeURL: fixture.home
        )

        let diagnostics = try #require(preview.changeSet.readerOutcomes.first).diagnostics
        #expect(diagnostics.contains {
            $0.kind == .codexCoexistingDuplicate(scope: .user)
        })
        #expect(preview.changeSet.linksToCreate.count == 1)
    }

    @Test
    func projectedGlobalMountReportsDifferentSourceWithoutWritingProjectLinks() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let globalSkill = try fixture.skill(name: "Review", leaf: "global-review")
        let projectSkill = try fixture.skill(name: "Review", leaf: "project-review")
        let globalCollection = try fixture.collection(skills: [globalSkill], mountedAgentIDs: [])
        let projectCollection = try fixture.collection(skills: [projectSkill], mountedAgentIDs: [])
        _ = try fixture.addProjectBinding(collection: projectCollection)

        let preview = try ProjectBindingService.globalMountReaderImpactPreview(
            collectionID: globalCollection.id,
            agentID: "cline",
            desiredMounted: true,
            modelContext: fixture.context,
            skills: [globalSkill, projectSkill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.library,
            homeURL: fixture.home,
            importedPaths: ["cline": fixture.officialRoot.path]
        )

        let change = try #require(preview.readerOutcomeChanges.first)
        #expect(change.after.contains {
            $0.kind == .codexCoexistingConflict(scope: .user)
        })
        #expect(ProjectBindingDiskSnapshot.inspectObject(
            at: fixture.project.appendingPathComponent(".agents/skills/review"),
            fileManager: .default
        ) == .missing)
        #expect(ProjectBindingDiskSnapshot.inspectObject(
            at: fixture.officialRoot.appendingPathComponent("review"),
            fileManager: .default
        ) == .missing)
    }

    @Test
    func legacyCodexMountUsesExactVersionEvidenceForProjectReaderImpact() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let globalSkill = try fixture.skill(name: "Review", leaf: "global-review")
        let projectSkill = try fixture.skill(name: "Review", leaf: "project-review")
        let globalCollection = try fixture.collection(
            skills: [globalSkill],
            mountedAgentIDs: []
        )
        let projectCollection = try fixture.collection(
            skills: [projectSkill],
            mountedAgentIDs: []
        )
        _ = try fixture.addProjectBinding(collection: projectCollection)

        let preview = try ProjectBindingService.globalMountReaderImpactPreview(
            collectionID: globalCollection.id,
            agentID: "codex",
            desiredMounted: true,
            modelContext: fixture.context,
            skills: [globalSkill, projectSkill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.library,
            homeURL: fixture.home,
            importedPaths: ["codex": fixture.legacyRoot.path],
            installedCodexVersion: fixture.validatedVersion
        )

        let change = try #require(preview.readerOutcomeChanges.first)
        #expect(change.surfaceID == "codex-cli")
        #expect(change.after.contains {
            $0.kind == .codexCoexistingConflict(scope: .user)
                && $0.relatedPath == fixture.legacyRoot.appendingPathComponent("review")
        })
        #expect(ProjectBindingDiskSnapshot.inspectObject(
            at: fixture.legacyRoot.appendingPathComponent("review"),
            fileManager: .default
        ) == .missing)
    }

    @Test
    func legacyCodexMountFailsClosedWhenReaderVersionIsNotValidated() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let globalSkill = try fixture.skill(name: "Review", leaf: "global-review")
        let projectSkill = try fixture.skill(name: "Review", leaf: "project-review")
        let globalCollection = try fixture.collection(
            skills: [globalSkill],
            mountedAgentIDs: []
        )
        let projectCollection = try fixture.collection(
            skills: [projectSkill],
            mountedAgentIDs: []
        )
        _ = try fixture.addProjectBinding(collection: projectCollection)

        #expect(throws: GlobalMountReaderImpactError.self) {
            try ProjectBindingService.globalMountReaderImpactPreview(
                collectionID: globalCollection.id,
                agentID: "codex",
                desiredMounted: true,
                modelContext: fixture.context,
                skills: [globalSkill, projectSkill],
                compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.library,
                homeURL: fixture.home,
                importedPaths: ["codex": fixture.legacyRoot.path],
                installedCodexVersion: .versionUnknown(rawOutput: nil)
            )
        }
    }

    @Test
    func projectBindingPathIsProtectedFromGlobalUnmount() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        let collection = try fixture.collection(skills: [skill], mountedAgentIDs: ["cline"])
        _ = try fixture.addProjectBinding(collection: collection)
        let projectDestination = fixture.project.appendingPathComponent(".agents/skills")

        let preview = try ProjectBindingService.globalMountReaderImpactPreview(
            collectionID: collection.id,
            agentID: "cline",
            desiredMounted: false,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.library,
            homeURL: fixture.home,
            importedPaths: ["cline": projectDestination.path]
        )

        #expect(preview.protectedProjectMemberSkillIDs == [skill.persistenceID])
        #expect(preview.readerOutcomeChanges.isEmpty)
    }

    @Test
    func collectionDeletionPreviewsSharedDestinationUnmountsInExecutionOrder() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        let collection = try fixture.collection(
            skills: [skill],
            mountedAgentIDs: ["warp", "cline"]
        )
        _ = try fixture.addProjectBinding(collection: collection)
        _ = try fixture.installOfficialLink(for: skill)

        let preview = try ProjectBindingService.collectionDeletionPreview(
            collectionID: collection.id,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.library,
            homeURL: fixture.home,
            importedPaths: [
                "cline": fixture.officialRoot.path,
                "warp": fixture.officialRoot.path,
            ]
        )

        #expect(preview.globalMountReaderImpacts.map(\.agentID) == ["cline", "warp"])
        #expect(preview.globalMountReaderImpacts[0].readerOutcomeChanges.isEmpty)
        #expect(preview.globalMountReaderImpacts[1].previouslyRemovedAgentIDs == ["cline"])
        #expect(!preview.globalMountReaderImpacts[1].readerOutcomeChanges.isEmpty)
    }

    @Test
    func globalUnmountPreviewMatchesExecutionForRelativeSymlinkTargets() throws {
        let fixture = try LegacyMountMigrationFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.skill(name: "Review")
        let collection = try fixture.collection(skills: [skill], mountedAgentIDs: ["cline"])
        _ = try fixture.addProjectBinding(collection: collection)
        try FileManager.default.createDirectory(
            at: fixture.officialRoot,
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: fixture.officialRoot.appendingPathComponent("review").path,
            withDestinationPath: "../../../library/review"
        )

        let preview = try ProjectBindingService.globalMountReaderImpactPreview(
            collectionID: collection.id,
            agentID: "cline",
            desiredMounted: false,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.library,
            homeURL: fixture.home,
            importedPaths: ["cline": fixture.officialRoot.path]
        )

        #expect(!preview.readerOutcomeChanges.isEmpty)
    }
}
