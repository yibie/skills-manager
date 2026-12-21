import Foundation
import Testing
@testable import SkillsManager

struct CollectionSupportTests {
    private func skill(
        id: String,
        name: String,
        directoryPath: URL? = nil,
        sourceURL: URL? = nil,
        provenanceSkillID: String? = nil
    ) -> Skill {
        let directoryPath = directoryPath ?? URL(fileURLWithPath: "/tmp/sk/\(name)")
        return Skill(
            id: id, name: name, displayName: name,
            baseDescription: "", baseDescriptionLocale: "en", localizedDescription: nil,
            source: .local, version: nil,
            filePath: directoryPath.appendingPathComponent("SKILL.md"),
            directoryPath: directoryPath,
            provenance: SkillProvenance(
                provider: sourceURL == nil ? .manual : .skillsManager,
                sourceURL: sourceURL,
                skillID: provenanceSkillID
            ),
            compatibleAgents: [], tags: [], markdownContent: "", frontmatter: [:]
        )
    }

    @Test
    func resolvesStableIDBeforeLegacyID() {
        let stable = skill(
            id: "legacy:wrong",
            name: "review",
            sourceURL: URL(string: "https://github.com/example/repo"),
            provenanceSkillID: "review"
        )
        let legacyCollision = skill(id: stable.persistenceID, name: "other")

        let result = CollectionSupport.resolveMemberIDs([stable.persistenceID], skills: [stable, legacyCollision])

        #expect(result.members.map(\.id) == ["legacy:wrong"])
        #expect(result.missingIDs.isEmpty)
        #expect(result.reconciledIDs == [stable.persistenceID])
    }

    @Test
    func resolvesLegacyIDAndReconcilesToStableID() {
        let current = skill(
            id: "legacy:review",
            name: "review",
            sourceURL: URL(string: "https://github.com/example/repo"),
            provenanceSkillID: "review"
        )

        let result = CollectionSupport.resolveMemberIDs(["legacy:review"], skills: [current])

        #expect(result.members == [current])
        #expect(result.missingIDs.isEmpty)
        #expect(result.reconciledIDs == [current.persistenceID])
    }

    // 迁移后 Universal id 从 path-keyed 变 sanitized name-keyed:精确候选 → 重写到稳定 id
    @Test
    func rewritesMigratedUniversalPathKeyedIDByExactCandidate() {
        let skills = [
            skill(id: "universal:code-review", name: "Code Review"),
            skill(id: "local:commit", name: "commit"),
        ]
        let result = CollectionSupport.reconcileMemberIDs(
            ["universal:/Users/x/.codex/skills/Code Review", "local:commit"],
            skills: skills
        )
        #expect(result == skills.map(\.persistenceID))
    }

    // 库里没有同名技能:保持原 id(诚实显示缺失)
    @Test
    func keepsUnresolvedID() {
        #expect(CollectionSupport.reconcileMemberIDs(["local:ghost"], skills: []) == ["local:ghost"])
        let skills = [skill(id: "local:commit", name: "commit")]
        #expect(CollectionSupport.reconcileMemberIDs(["local:ghost"], skills: skills) == ["local:ghost"])
        #expect(CollectionSupport.resolveMemberIDs(["local:ghost"], skills: skills).missingIDs == ["local:ghost"])
    }

    @Test
    func doesNotRebindGenericStalePathOrSourceIDByName() {
        let skills = [skill(id: "local:commit", name: "commit")]

        #expect(CollectionSupport.reconcileMemberIDs(
            ["local:/Users/x/.codex/skills/commit", "plugin:old:commit", "universal:other/commit"],
            skills: skills
        ) == ["local:/Users/x/.codex/skills/commit", "plugin:old:commit", "universal:other/commit"])
    }

    @Test
    func keepsUniversalPathMissingWithoutExactMigratedCandidate() {
        let skills = [
            skill(id: "local:review", name: "review"),
            skill(id: "plugin:src:plug:review", name: "review"),
        ]
        let old = "universal:/Users/x/.codex/skills/review"

        #expect(CollectionSupport.resolveMemberIDs([old], skills: skills).missingIDs == [old])
    }

    @Test
    func protectsMembersMountedBySameCollectionThroughSharedDestination() {
        let shared = skill(id: "local:shared", name: "shared")
        let collection = CollectionRecord(
            name: "Shared destination",
            memberSkillIDs: [shared.persistenceID],
            mountedAgentIDs: ["cline", "warp"]
        )

        #expect(CollectionSupport.protectedMountedMemberIDs(
            excluding: collection,
            agentID: "cline",
            collections: [collection],
            skills: [shared],
            importedPaths: [:]
        ) == [shared.persistenceID])
    }

    /// Another Collection enabled natively for the same agent holds no link, so it protects none.
    @Test
    func aNativeEdgeProtectsNoLink() {
        let shared = skill(id: "local:shared", name: "shared")
        let mine = CollectionRecord(name: "Mine", memberSkillIDs: [shared.persistenceID], mountedAgentIDs: ["claude-code"])
        let native = CollectionRecord(name: "Native", memberSkillIDs: [shared.persistenceID], mountedAgentIDs: ["claude-code"])

        #expect(CollectionSupport.protectedMountedMemberIDs(
            excluding: mine, agentID: "claude-code", collections: [mine, native], skills: [shared], importedPaths: [:]
        ) == [shared.persistenceID])
        #expect(CollectionSupport.protectedMountedMemberIDs(
            excluding: mine, agentID: "claude-code", collections: [mine, native], skills: [shared], importedPaths: [:],
            nativeEdges: [CollectionMountIntentEdge(collectionID: native.id, agentID: "claude-code")]
        ).isEmpty)
    }

    @Test
    func protectsMembersMountedByOtherCollectionsThroughSharedDestination() {
        let shared = skill(id: "local:shared", name: "shared")
        let mine = CollectionRecord(
            name: "Mine",
            memberSkillIDs: [shared.persistenceID],
            mountedAgentIDs: ["amp"]
        )
        let kimi = CollectionRecord(
            name: "Kimi",
            memberSkillIDs: [shared.persistenceID],
            mountedAgentIDs: ["kimi-cli"]
        )
        let replit = CollectionRecord(
            name: "Replit",
            memberSkillIDs: [shared.persistenceID],
            mountedAgentIDs: ["replit"]
        )

        #expect(CollectionSupport.protectedMountedMemberIDs(
            excluding: mine,
            agentID: "amp",
            collections: [mine, kimi, replit],
            skills: [shared],
            importedPaths: [:]
        ) == [shared.persistenceID])
    }

    @Test
    func ignoresReferencesMountedToDistinctDestinations() {
        let shared = skill(id: "local:shared", name: "shared")
        let mine = CollectionRecord(name: "Mine", memberSkillIDs: [shared.persistenceID], mountedAgentIDs: ["codex"])
        let differentAgent = CollectionRecord(name: "Different", memberSkillIDs: [shared.persistenceID], mountedAgentIDs: ["claude-code"])

        #expect(CollectionSupport.protectedMountedMemberIDs(
            excluding: mine,
            agentID: "codex",
            collections: [mine, differentAgent],
            skills: [shared],
            importedPaths: [:]
        ).isEmpty)
    }

    @Test
    func resolvesImportedAndSymlinkedDestinationAliases() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("collection-destination-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("shared")
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: alias.path,
            withDestinationPath: destination.path
        )
        let shared = skill(id: "local:shared", name: "shared")
        let mine = CollectionRecord(
            name: "Mine",
            memberSkillIDs: [shared.persistenceID],
            mountedAgentIDs: ["cursor"]
        )
        let other = CollectionRecord(
            name: "Other",
            memberSkillIDs: [shared.persistenceID],
            mountedAgentIDs: ["codex"]
        )

        #expect(CollectionSupport.protectedMountedMemberIDs(
            excluding: mine,
            agentID: "cursor",
            collections: [mine, other],
            skills: [shared],
            importedPaths: ["cursor": alias.path, "codex": destination.path]
        ) == [shared.persistenceID])
    }

    @Test
    func collectionDeletionKeepsSharedLinkUntilLastIntentEdge() {
        let shared = skill(id: "local:shared", name: "shared")
        let collection = CollectionRecord(
            name: "Delete me",
            memberSkillIDs: [shared.persistenceID],
            mountedAgentIDs: ["cline", "warp"]
        )

        #expect(CollectionSupport.protectedMountedMemberIDs(
            excluding: collection,
            agentID: "cline",
            collections: [collection],
            skills: [shared],
            importedPaths: [:]
        ) == [shared.persistenceID])

        collection.mountedAgentIDs.removeAll { $0 == "cline" }

        #expect(CollectionSupport.protectedMountedMemberIDs(
            excluding: collection,
            agentID: "warp",
            collections: [collection],
            skills: [shared],
            importedPaths: [:]
        ).isEmpty)
    }

    @Test
    func removedMembersAreUnmountedOnlyWhenUnprotectedAtDestination() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("collection-member-removal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let agentDir = root.appendingPathComponent("claude-skills")
        let canonicalDir = root.appendingPathComponent("canonical")
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)

        func makeManaged(_ name: String) throws -> Skill {
            let dir = canonicalDir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "---\nname: \(name)\n---\n".write(
                to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8
            )
            try "1\n".write(
                to: dir.appendingPathComponent(SymlinkInstaller.managedMarkerName),
                atomically: true, encoding: .utf8
            )
            return Skill(
                id: "universal:\(name)", name: name, displayName: name,
                baseDescription: "", baseDescriptionLocale: "en", localizedDescription: nil,
                source: .local, version: nil,
                filePath: dir.appendingPathComponent("SKILL.md"),
                directoryPath: dir, canonicalPath: dir, storeRoot: .canonical,
                compatibleAgents: [], tags: [], markdownContent: "", frontmatter: [:]
            )
        }

        let kept = try makeManaged("kept")
        let droppedOnlyHere = try makeManaged("dropped-only-here")
        let droppedShared = try makeManaged("dropped-shared")
        let droppedProjectBound = try makeManaged("dropped-project")
        let allSkills = [kept, droppedOnlyHere, droppedShared, droppedProjectBound]

        _ = try ActivationService.mount(
            skills: allSkills, agentSkillsDir: agentDir, canonicalDir: canonicalDir
        )

        let previousIDs = allSkills.map(\.persistenceID)
        let edited = CollectionRecord(
            name: "Edited",
            memberSkillIDs: [kept.persistenceID],
            mountedAgentIDs: ["claude-code"]
        )
        let otherMounted = CollectionRecord(
            name: "Other",
            memberSkillIDs: [droppedShared.persistenceID],
            mountedAgentIDs: ["claude-code"]
        )
        let protectedProjectLink = agentDir.resolvingSymlinksInPath()
            .appendingPathComponent("dropped-project").standardizedFileURL.path

        let unmountable = CollectionSupport.unmountableRemovedMembers(
            previousMemberSkillIDs: previousIDs,
            currentMemberSkillIDs: edited.memberSkillIDs,
            agentID: "claude-code",
            agentSkillsDir: agentDir,
            collections: [edited, otherMounted],
            skills: allSkills,
            protectedProjectLinkPaths: [protectedProjectLink],
            importedPaths: ["claude-code": agentDir.path]
        )

        #expect(unmountable.map(\.persistenceID) == [droppedOnlyHere.persistenceID])

        let report = ActivationService.unmount(
            skills: unmountable, agentSkillsDir: agentDir, canonicalDir: canonicalDir
        )
        #expect(report.changed == [droppedOnlyHere.id])
        #expect(!FileManager.default.fileExists(atPath: agentDir.appendingPathComponent("dropped-only-here").path))
        #expect(FileManager.default.fileExists(atPath: agentDir.appendingPathComponent("kept").path))
        #expect(FileManager.default.fileExists(atPath: agentDir.appendingPathComponent("dropped-shared").path))
        #expect(FileManager.default.fileExists(atPath: agentDir.appendingPathComponent("dropped-project").path))
    }
}
