import Foundation

struct CollectionMountIntentEdge: Hashable, Sendable {
    let collectionID: UUID
    let agentID: String
}

/// 组成员 id 维护。新写入使用 Skill.persistenceID;读取兼容旧 skill.id。
/// 仅兼容早期 Universal path-keyed 迁移: `universal:/path/to/review`
/// 可重写到精确的 `universal:review`。其他旧 path/source id 保持缺失。
enum CollectionSupport {
    struct Resolution: Equatable {
        var members: [Skill]
        var missingIDs: [String]
        var reconciledIDs: [String]
    }

    static func resolveMemberIDs(_ ids: [String], skills: [Skill]) -> Resolution {
        var members: [Skill] = []
        var missingIDs: [String] = []
        var reconciledIDs: [String] = []

        for id in ids {
            guard let skill = resolveMemberID(id, skills: skills) else {
                missingIDs.append(id)
                reconciledIDs.append(id)
                continue
            }
            members.append(skill)
            reconciledIDs.append(skill.persistenceID)
        }

        return Resolution(members: members, missingIDs: missingIDs, reconciledIDs: reconciledIDs)
    }

    static func reconcileMemberIDs(_ ids: [String], skills: [Skill]) -> [String] {
        resolveMemberIDs(ids, skills: skills).reconciledIDs
    }

    /// The current ID for a project link row stored under a pre-3.0 shared GitHub ID: the
    /// Skill that shares it and whose link name the row carries. Nil when none matches.
    static func reconciledLinkSkillID(_ id: String, linkPath: String, skills: [Skill]) -> String? {
        guard !skills.contains(where: { $0.persistenceID == id }) else { return nil }
        let name = URL(fileURLWithPath: linkPath).lastPathComponent
        return skills.first {
            $0.legacyPersistenceID == id && SymlinkInstaller.sanitize($0.name) == name
        }?.persistenceID
    }

    static func memberID(_ id: String, matches skill: Skill, skills: [Skill]) -> Bool {
        guard let resolved = resolveMemberID(id, skills: skills) else { return false }
        return resolved.persistenceID == skill.persistenceID || resolved.id == skill.id
    }

    /// Protect links referenced by any remaining intent edge at the same physical Destination.
    /// The current `(Collection, Agent)` edge is the only edge excluded from the scan.
    static func protectedMountedMemberIDs(
        excluding collection: CollectionRecord,
        agentID: String,
        collections: [CollectionRecord],
        skills: [Skill],
        importedPaths: [String: String] = AgentRegistry.storedImportedAgentFolders(),
        nativeEdges: Set<CollectionMountIntentEdge> = []
    ) -> Set<String> {
        protectedMountedMemberIDs(
            atDestinationOf: agentID,
            excluding: [CollectionMountIntentEdge(
                collectionID: collection.id,
                agentID: agentID
            )],
            collections: collections,
            skills: skills,
            importedPaths: importedPaths,
            nativeEdges: nativeEdges
        )
    }

    static func protectedMountedMemberIDs(
        atDestinationOf agentID: String,
        excluding excludedEdges: Set<CollectionMountIntentEdge>,
        collections: [CollectionRecord],
        skills: [Skill],
        importedPaths: [String: String] = AgentRegistry.storedImportedAgentFolders(),
        nativeEdges: Set<CollectionMountIntentEdge> = []
    ) -> Set<String> {
        // A native edge loads from harness config, not links: it protects no link.
        let excludedEdges = excludedEdges.union(nativeEdges)
        guard let currentAgent = AgentRegistry.agent(id: agentID) else { return [] }
        let currentDestination = AgentRegistry.resolvedSkillsDir(
            for: currentAgent,
            importedPaths: importedPaths
        ).resolvingSymlinksInPath().standardizedFileURL.path

        // ponytail: O(n²) collection/member scan; add a per-agent index only if real collection scale makes this measurable.
        return Set(collections.flatMap { candidate in
            candidate.mountedAgentIDs.flatMap { candidateAgentID -> [Skill] in
                guard !excludedEdges.contains(CollectionMountIntentEdge(
                          collectionID: candidate.id,
                          agentID: candidateAgentID
                      )),
                      let candidateAgent = AgentRegistry.agent(id: candidateAgentID),
                      AgentRegistry.resolvedSkillsDir(
                        for: candidateAgent,
                        importedPaths: importedPaths
                      ).resolvingSymlinksInPath().standardizedFileURL.path == currentDestination
                else { return [] }
                return resolveMemberIDs(candidate.memberSkillIDs, skills: skills).members
            }
        }.map(\.persistenceID))
    }

    /// Project Bindings and their ledgers own paths independently of global Mount intent.
    /// A global Unmount must never pass a member at one of those exact physical paths to
    /// ActivationService, even when an imported Agent folder aliases the Project directory.
    static func protectedProjectMemberIDs(
        collection: CollectionRecord,
        skills: [Skill],
        agentSkillsDir: URL,
        protectedLinkPaths: Set<String>
    ) -> Set<String> {
        protectedProjectMemberIDs(
            members: resolveMemberIDs(collection.memberSkillIDs, skills: skills).members,
            agentSkillsDir: agentSkillsDir,
            protectedLinkPaths: protectedLinkPaths
        )
    }

    static func protectedProjectMemberIDs(
        members: [Skill],
        agentSkillsDir: URL,
        protectedLinkPaths: Set<String>
    ) -> Set<String> {
        let physicalDirectory = agentSkillsDir
            .standardizedFileURL
            .resolvingSymlinksInPath()
        return Set(members.compactMap { skill in
            let linkPath = physicalDirectory
                .appendingPathComponent(SymlinkInstaller.sanitize(skill.name))
                .standardizedFileURL.path
            return protectedLinkPaths.contains(linkPath) ? skill.persistenceID : nil
        })
    }

    /// Members removed from `collection` whose global link at `agentID` is no longer protected
    /// by another link-mounted Collection at the same physical destination or a Project Binding.
    static func unmountableRemovedMembers(
        previousMemberSkillIDs: [String],
        currentMemberSkillIDs: [String],
        agentID: String,
        agentSkillsDir: URL,
        collections: [CollectionRecord],
        skills: [Skill],
        protectedProjectLinkPaths: Set<String> = [],
        importedPaths: [String: String] = AgentRegistry.storedImportedAgentFolders(),
        nativeEdges: Set<CollectionMountIntentEdge> = []
    ) -> [Skill] {
        let previousMembers = resolveMemberIDs(previousMemberSkillIDs, skills: skills).members
        let currentIDs = Set(resolveMemberIDs(currentMemberSkillIDs, skills: skills).members.map(\.persistenceID))
        let removed = previousMembers.filter { !currentIDs.contains($0.persistenceID) }
        guard !removed.isEmpty else { return [] }

        let sharedProtected = protectedMountedMemberIDs(
            atDestinationOf: agentID,
            excluding: [],
            collections: collections,
            skills: skills,
            importedPaths: importedPaths,
            nativeEdges: nativeEdges
        )
        let projectProtected = protectedProjectMemberIDs(
            members: removed,
            agentSkillsDir: agentSkillsDir,
            protectedLinkPaths: protectedProjectLinkPaths
        )
        let allProtected = sharedProtected.union(projectProtected)
        return removed.filter { !allProtected.contains($0.persistenceID) }
    }

    private static func resolveMemberID(_ id: String, skills: [Skill]) -> Skill? {
        if let stable = skills.first(where: { $0.persistenceID == id }) {
            return stable
        }
        if let legacy = skills.first(where: { $0.id == id }) {
            return legacy
        }
        // A pre-3.0 shared GitHub ID: the first Skill, as it resolved before.
        if let shared = skills.first(where: { $0.legacyPersistenceID == id }) {
            return shared
        }

        guard let migratedUniversalID = migratedUniversalID(from: id) else {
            return nil
        }
        return skills.first { $0.id == migratedUniversalID }
    }

    private static func migratedUniversalID(from id: String) -> String? {
        guard id.hasPrefix("universal:/") else { return nil }
        let path = String(id.dropFirst("universal:".count))
        guard path.contains("/") else { return nil }
        guard let name = path.split(separator: "/").last.map(String.init), !name.isEmpty else {
            return nil
        }
        return "universal:\(SymlinkInstaller.sanitize(name))"
    }
}
