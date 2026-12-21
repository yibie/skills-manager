import Darwin
import Foundation
import SwiftData

struct ProjectBindingCollectionSnapshot: Sendable {
    let id: UUID
    let memberSkillIDs: [String]

    init(id: UUID, memberSkillIDs: [String]) {
        self.id = id
        self.memberSkillIDs = memberSkillIDs
    }

    init(_ record: CollectionRecord) {
        id = record.id
        memberSkillIDs = record.memberSkillIDs
    }
}

struct ProjectBindingIntentSnapshot: Equatable, Sendable {
    let id: UUID
    let projectID: UUID
    let collectionID: UUID
    let destinationIDs: [String]

    init(id: UUID, projectID: UUID, collectionID: UUID, destinationIDs: [String]) {
        self.id = id
        self.projectID = projectID
        self.collectionID = collectionID
        self.destinationIDs = destinationIDs
    }

    init(_ record: ProjectCollectionBindingRecord) {
        id = record.id
        projectID = record.projectID
        collectionID = record.collectionID
        destinationIDs = record.destinationIDs
    }

    func makeRecord(createdAt: Date = Date()) -> ProjectCollectionBindingRecord {
        ProjectCollectionBindingRecord(
            id: id,
            projectID: projectID,
            collectionID: collectionID,
            destinationIDs: destinationIDs,
            createdAt: createdAt
        )
    }
}

struct ManagedProjectLinkSnapshot: Equatable, Sendable {
    let id: UUID
    let projectID: UUID
    let destinationID: String
    let skillID: String
    let linkPath: String
    let lastWrittenTargetPath: String
    let cleanupState: String

    init(
        id: UUID,
        projectID: UUID,
        destinationID: String,
        skillID: String,
        linkPath: String,
        lastWrittenTargetPath: String,
        cleanupState: String = ManagedProjectLinkCleanupState.active.rawValue
    ) {
        self.id = id
        self.projectID = projectID
        self.destinationID = destinationID
        self.skillID = skillID
        self.linkPath = linkPath
        self.lastWrittenTargetPath = lastWrittenTargetPath
        self.cleanupState = cleanupState
    }

    init(_ record: ManagedProjectLinkRecord) {
        id = record.id
        projectID = record.projectID
        destinationID = record.destinationID
        skillID = record.skillID
        linkPath = record.linkPath
        lastWrittenTargetPath = record.lastWrittenTargetPath
        cleanupState = record.cleanupState
    }
}

enum ProjectBindingProjectAvailability: Equatable, Sendable {
    case available(BoundProjectSnapshot)
    case unavailable(BoundProjectIssue)
}

struct ProjectBindingProjectSnapshot: Equatable, Sendable {
    let id: UUID
    let locatorPath: String
    let availability: ProjectBindingProjectAvailability
}

struct ProjectBindingGraphInput: Sendable {
    let projects: [ProjectBindingProjectSnapshot]
    let bindings: [ProjectBindingIntentSnapshot]
    let collections: [ProjectBindingCollectionSnapshot]
    let skills: [Skill]
    let compatibility: ProjectBindingCompatibility
    let canonicalLibraryURL: URL
    let homeURL: URL

    init(
        projects: [ProjectBindingProjectSnapshot],
        bindings: [ProjectBindingIntentSnapshot],
        collections: [ProjectBindingCollectionSnapshot],
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.projects = projects
        self.bindings = bindings
        self.collections = collections
        self.skills = skills
        self.compatibility = compatibility
        self.canonicalLibraryURL = canonicalLibraryURL
        self.homeURL = homeURL
    }

    init(
        projectRecords: [BoundProjectRecord],
        projectValidations: [UUID: Result<BoundProjectSnapshot, BoundProjectIssue>],
        bindingRecords: [ProjectCollectionBindingRecord],
        collectionRecords: [CollectionRecord],
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        projects = projectRecords.map { record in
            let availability: ProjectBindingProjectAvailability
            switch projectValidations[record.id] {
            case let .success(snapshot):
                availability = .available(snapshot)
            case let .failure(issue):
                availability = .unavailable(issue)
            case nil:
                availability = .unavailable(.projectUnavailable)
            }
            return ProjectBindingProjectSnapshot(
                id: record.id,
                locatorPath: record.path,
                availability: availability
            )
        }
        bindings = bindingRecords.map(ProjectBindingIntentSnapshot.init)
        collections = collectionRecords.map(ProjectBindingCollectionSnapshot.init)
        self.skills = skills
        self.compatibility = compatibility
        self.canonicalLibraryURL = canonicalLibraryURL
        self.homeURL = homeURL
    }
}

struct ExpectedProjectLinkKey: Hashable, Comparable, Sendable {
    let projectID: UUID
    let physicalDestinationPath: String
    let linkName: String

    static func < (lhs: ExpectedProjectLinkKey, rhs: ExpectedProjectLinkKey) -> Bool {
        if lhs.projectID.uuidString != rhs.projectID.uuidString {
            return lhs.projectID.uuidString < rhs.projectID.uuidString
        }
        if lhs.physicalDestinationPath != rhs.physicalDestinationPath {
            return lhs.physicalDestinationPath < rhs.physicalDestinationPath
        }
        return lhs.linkName < rhs.linkName
    }
}

struct ExpectedProjectLink: Equatable, Sendable {
    let key: ExpectedProjectLinkKey
    let projectRootURL: URL
    let linkURL: URL
    let canonicalSourceURL: URL
    let bindingIDs: [UUID]
    let destinationIDs: [String]
    let skillIDs: [String]
    let volumeSupportsCaseSensitiveNames: Bool
}

enum ProjectBindingConflictKind: Equatable, Sendable {
    case missingCollection(UUID)
    case missingSkill(String)
    case unsupportedDestination(String)
    case differentCanonicalSources([String])
    case canonicalSourceMissing(String)
    case canonicalSourceUnavailable(String)
    case destinationUnavailable(String)
    case destinationIsNotDirectory
    case directoryNameCollision([String])
    case realObject
    case wrongSourceSymlink(rawTargetPath: String)
    case unownedCanonicalLink
}

struct ProjectBindingConflict: Equatable, Sendable {
    let projectID: UUID?
    let bindingIDs: [UUID]
    let destinationIDs: [String]
    let skillIDs: [String]
    let linkPath: String?
    let kind: ProjectBindingConflictKind
}

enum ProjectUnavailableReason: Equatable, Sendable {
    case missingRecord
    case validationFailed(BoundProjectIssue)
}

struct ProjectBindingUnavailableProject: Equatable, Sendable {
    let projectID: UUID
    let bindingIDs: [UUID]
    let reason: ProjectUnavailableReason
}

struct ExpectedProjectGraph: Equatable, Sendable {
    let links: [ExpectedProjectLink]
    let conflicts: [ProjectBindingConflict]
    let unavailableProjects: [ProjectBindingUnavailableProject]
}

enum ProjectCanonicalSourceObservation: Equatable, Sendable {
    case available
    case missing
    case unavailable(String)
}

enum ProjectFilesystemObjectObservation: Equatable, Sendable {
    case missing
    case symbolicLink(rawTargetPath: String)
    case realFile
    case directory
    case unavailable(String)
}

struct ProjectDirectoryEntryObservation: Equatable, Sendable {
    let name: String
    let object: ProjectFilesystemObjectObservation
}

enum ProjectDestinationDirectoryState: Equatable, Sendable {
    case missing
    case available(entries: [ProjectDirectoryEntryObservation])
    case notDirectory
    case unavailable(String)
}

struct ProjectDestinationDiskSnapshot: Equatable, Sendable {
    let projectID: UUID
    let physicalPath: String
    let volumeSupportsCaseSensitiveNames: Bool
    let state: ProjectDestinationDirectoryState
}

struct ProjectBindingDiskSnapshot: Equatable, Sendable {
    let canonicalSources: [String: ProjectCanonicalSourceObservation]
    let destinations: [String: ProjectDestinationDiskSnapshot]
    let exactObjects: [String: ProjectFilesystemObjectObservation]

    static func capture(
        graph: ExpectedProjectGraph,
        managedLinks: [ManagedProjectLinkSnapshot],
        fileManager: FileManager = .default
    ) -> ProjectBindingDiskSnapshot {
        var canonicalSources: [String: ProjectCanonicalSourceObservation] = [:]
        var destinations: [String: ProjectDestinationDiskSnapshot] = [:]
        var exactObjects: [String: ProjectFilesystemObjectObservation] = [:]

        for link in graph.links {
            let sourcePath = link.canonicalSourceURL.standardizedFileURL.path
            if canonicalSources[sourcePath] == nil {
                canonicalSources[sourcePath] = inspectCanonicalSource(
                    at: link.canonicalSourceURL,
                    fileManager: fileManager
                )
            }

            let destinationPath = link.key.physicalDestinationPath
            if destinations[destinationPath] == nil {
                destinations[destinationPath] = ProjectDestinationDiskSnapshot(
                    projectID: link.key.projectID,
                    physicalPath: destinationPath,
                    volumeSupportsCaseSensitiveNames: link.volumeSupportsCaseSensitiveNames,
                    state: inspectDestinationDirectory(
                        at: URL(fileURLWithPath: destinationPath),
                        fileManager: fileManager
                    )
                )
            }

            let linkPath = link.linkURL.standardizedFileURL.path
            if exactObjects[linkPath] == nil {
                exactObjects[linkPath] = inspectObject(
                    at: link.linkURL,
                    fileManager: fileManager
                )
            }
        }

        for ledger in managedLinks {
            let path = URL(fileURLWithPath: ledger.linkPath).standardizedFileURL.path
            if exactObjects[path] == nil {
                exactObjects[path] = inspectObject(
                    at: URL(fileURLWithPath: path),
                    fileManager: fileManager
                )
            }
        }

        return ProjectBindingDiskSnapshot(
            canonicalSources: canonicalSources,
            destinations: destinations,
            exactObjects: exactObjects
        )
    }

    static func inspectCanonicalSource(
        at url: URL,
        fileManager: FileManager
    ) -> ProjectCanonicalSourceObservation {
        let source = url.standardizedFileURL.resolvingSymlinksInPath()
        switch inspectObject(at: source, fileManager: fileManager) {
        case .missing:
            return .missing
        case let .unavailable(reason):
            return .unavailable(reason)
        case .directory:
            let skillFile = source.appendingPathComponent("SKILL.md")
            switch inspectObject(at: skillFile, fileManager: fileManager) {
            case .missing:
                return .missing
            case let .unavailable(reason):
                return .unavailable(reason)
            case .realFile:
                return .available
            case .directory:
                return .unavailable(String(localized: "SKILL.md is a directory"))
            case .symbolicLink:
                let resolvedSkillFile = skillFile.resolvingSymlinksInPath().standardizedFileURL
                guard resolvedSkillFile.path != skillFile.standardizedFileURL.path else {
                    return .unavailable(String(localized: "SKILL.md symlink could not be resolved"))
                }
                switch inspectObject(at: resolvedSkillFile, fileManager: fileManager) {
                case .realFile:
                    return .available
                case .missing:
                    return .missing
                case .directory:
                    return .unavailable(String(localized: "SKILL.md is a directory"))
                case .symbolicLink:
                    return .unavailable(String(localized: "SKILL.md symlink could not be resolved"))
                case let .unavailable(reason):
                    return .unavailable(reason)
                }
            }
        case .realFile, .symbolicLink:
            return .unavailable(String(localized: "Canonical source is not a directory"))
        }
    }

    private static func inspectDestinationDirectory(
        at url: URL,
        fileManager: FileManager
    ) -> ProjectDestinationDirectoryState {
        switch inspectObject(at: url, fileManager: fileManager) {
        case .missing:
            return .missing
        case let .unavailable(reason):
            return .unavailable(reason)
        case .realFile:
            return .notDirectory
        case .symbolicLink:
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path != url.standardizedFileURL.path else {
                return .unavailable(String(localized: "Destination symlink could not be resolved"))
            }
            return inspectDestinationDirectory(at: resolved, fileManager: fileManager)
        case .directory:
            do {
                let names = try fileManager.contentsOfDirectory(atPath: url.path).sorted()
                return .available(entries: names.map { name in
                    ProjectDirectoryEntryObservation(
                        name: name,
                        object: inspectObject(
                            at: url.appendingPathComponent(name),
                            fileManager: fileManager
                        )
                    )
                })
            } catch {
                return .unavailable(error.localizedDescription)
            }
        }
    }

    static func inspectObject(
        at url: URL,
        fileManager: FileManager
    ) -> ProjectFilesystemObjectObservation {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return .missing
            }
            return .unavailable(
                POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription
            )
        }

        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return .directory
        case S_IFLNK:
            do {
                return .symbolicLink(
                    rawTargetPath: try fileManager.destinationOfSymbolicLink(atPath: url.path)
                )
            } catch {
                return .unavailable(error.localizedDescription)
            }
        default:
            return .realFile
        }
    }
}

struct ProjectLinkCreate: Equatable, Sendable {
    let key: ExpectedProjectLinkKey
    let linkPath: String
    let targetPath: String
    let bindingIDs: [UUID]
    let destinationIDs: [String]
    let skillIDs: [String]
    let existingLedgerID: UUID?
}

struct ProjectLinkRemove: Equatable, Sendable {
    let ledgerID: UUID
    let projectID: UUID
    let destinationID: String
    let skillID: String
    let linkPath: String
    let expectedRawTargetPath: String
    let observedRawTargetPath: String?
    let linkWasMissing: Bool
}

struct ProjectLinkRetarget: Equatable, Sendable {
    let ledgerID: UUID
    let ledgerDestinationID: String
    let ledgerSkillID: String
    let key: ExpectedProjectLinkKey
    let linkPath: String
    let oldRawTargetPath: String
    let newTargetPath: String
    let bindingIDs: [UUID]
    let destinationIDs: [String]
    let skillIDs: [String]
}

enum UnresolvedOwnedLinkReason: Equatable, Sendable {
    case cleanupDebt
    case unknownCleanupState(String)
    case duplicateLedgerRecords([UUID])
    case projectUnavailable(ProjectUnavailableReason)
    case incompleteExpectedGraph
    case conflictedExpectedGraph
    case changedExternally
    case replacedByRealObject
    case unavailable(String)
}

struct UnresolvedOwnedProjectLink: Equatable, Sendable {
    let ledgerID: UUID
    let projectID: UUID
    let linkPath: String
    let reason: UnresolvedOwnedLinkReason
}

struct ProjectBindingReaderOutcome: Equatable, Sendable {
    let key: ExpectedProjectLinkKey
    let bindingIDs: [UUID]
    let destinationID: String
    let surfaceID: String
    let diagnostics: [ReaderDiagnostic]
}

struct ProjectBindingReaderOutcomeChange: Equatable, Sendable {
    let key: ExpectedProjectLinkKey
    let bindingIDs: [UUID]
    let destinationID: String
    let surfaceID: String
    let before: [ReaderDiagnostic]
    let after: [ReaderDiagnostic]
}

struct GlobalMountReaderImpactPreview: Equatable, Identifiable, Sendable {
    let collectionID: UUID
    let agentID: String
    let desiredMounted: Bool
    let expectedMemberSkillIDs: [String]
    let expectedMountedAgentIDs: [String]
    let previouslyRemovedAgentIDs: [String]
    let resolvedGlobalDestinationPath: String
    let protectedProjectMemberSkillIDs: Set<String>
    let readerOutcomeChanges: [ProjectBindingReaderOutcomeChange]

    var id: String {
        "\(collectionID.uuidString)|\(agentID)|\(desiredMounted)"
    }
}

enum GlobalMountReaderImpactError: Error, Equatable, LocalizedError {
    case collectionNotFound(UUID)
    case agentNotFound(String)
    case readerImpactUnverified(surfaceID: String, destinationID: String, reason: String)

    var errorDescription: String? {
        switch self {
        case let .collectionNotFound(id):
            String(localized: "Collection \(id.uuidString) no longer exists.")
        case let .agentNotFound(id):
            String(localized: "Agent \(id) is no longer registered.")
        case let .readerImpactUnverified(surfaceID, destinationID, reason):
            String(localized: "Reader impact for \(surfaceID) at \(destinationID) could not be verified: \(reason)")
        }
    }
}

struct ProjectBindingChangeSet: Equatable, Sendable {
    let linksToCreate: [ProjectLinkCreate]
    let linksToRemove: [ProjectLinkRemove]
    let linksToRetarget: [ProjectLinkRetarget]
    let excludeEntriesToAdd: [String]
    let excludeEntriesToRemove: [String]
    let conflicts: [ProjectBindingConflict]
    let unavailableProjects: [ProjectBindingUnavailableProject]
    let unresolvedOwnedLinks: [UnresolvedOwnedProjectLink]
    let readerOutcomes: [ProjectBindingReaderOutcome]
    let gitExcludeProbes: [GitExcludeProbe]
    /// Native harness config for `native:<harness>` destinations, planned beside the links.
    var configOperations: [ProjectNativeConfigOperation] = []
    var configNotices: [ProjectNativeConfigNotice] = []
}

extension ProjectBindingChangeSet {
    /// Same links, exclusions, conflicts and config operations, ignoring the file text each
    /// config operation was planned against. A global Amp change rewrites the user-level list
    /// mirrored in bound project files, which changes that text but not what this set does.
    func sameEffect(as other: ProjectBindingChangeSet) -> Bool {
        func configShape(_ set: ProjectBindingChangeSet) -> [String] {
            set.configOperations.map { "\($0.key) blocked:\($0.isBlocked)" }
        }
        return linksToCreate == other.linksToCreate
            && linksToRemove == other.linksToRemove
            && linksToRetarget == other.linksToRetarget
            && excludeEntriesToAdd == other.excludeEntriesToAdd
            && excludeEntriesToRemove == other.excludeEntriesToRemove
            && conflicts == other.conflicts
            && unavailableProjects == other.unavailableProjects
            && unresolvedOwnedLinks == other.unresolvedOwnedLinks
            && readerOutcomes == other.readerOutcomes
            && configShape(self) == configShape(other)
    }
}

struct ProjectBindingConfirmationPreview: Equatable, Sendable {
    let intent: ProjectBindingIntentSnapshot
    let changeSet: ProjectBindingChangeSet
    let projectPolicyChange: ProjectGitExcludePolicyChange?
    let proposedProject: ProposedBoundProject?

    init(
        intent: ProjectBindingIntentSnapshot,
        changeSet: ProjectBindingChangeSet,
        projectPolicyChange: ProjectGitExcludePolicyChange? = nil,
        proposedProject: ProposedBoundProject? = nil
    ) {
        self.intent = intent
        self.changeSet = changeSet
        self.projectPolicyChange = projectPolicyChange
        self.proposedProject = proposedProject
    }
}

struct ProposedBoundProject: Equatable, Sendable {
    let id: UUID
    let snapshot: BoundProjectSnapshot
    let manageGitExclude: Bool

    init(
        id: UUID = UUID(),
        snapshot: BoundProjectSnapshot,
        manageGitExclude: Bool
    ) {
        self.id = id
        self.snapshot = snapshot
        self.manageGitExclude = manageGitExclude
    }

    func makeRecord() -> BoundProjectRecord {
        snapshot.makeRecord(id: id, manageGitExclude: manageGitExclude)
    }
}

struct ProjectGitExcludePolicyChange: Equatable, Sendable {
    let projectID: UUID
    let expectedEnabled: Bool
    let desiredEnabled: Bool
    let affectedProjectIDs: [UUID]
    let affectedBindingIDs: [UUID]
    let affectedWorktreePaths: [String]
    let expectedPoliciesByProject: [UUID: Bool]

    init(
        projectID: UUID,
        expectedEnabled: Bool,
        desiredEnabled: Bool,
        affectedBindingIDs: [UUID],
        affectedProjectIDs: [UUID]? = nil,
        affectedWorktreePaths: [String] = [],
        expectedPoliciesByProject: [UUID: Bool]? = nil
    ) {
        let projectIDs = Array(Set(affectedProjectIDs ?? [projectID])).sorted(by: {
            $0.uuidString < $1.uuidString
        })
        self.projectID = projectID
        self.expectedEnabled = expectedEnabled
        self.desiredEnabled = desiredEnabled
        self.affectedProjectIDs = projectIDs
        self.affectedBindingIDs = Array(Set(affectedBindingIDs)).sorted(by: {
            $0.uuidString < $1.uuidString
        })
        self.affectedWorktreePaths = Array(Set(affectedWorktreePaths.map {
            URL(fileURLWithPath: $0).standardizedFileURL.path
        })).sorted()
        self.expectedPoliciesByProject = expectedPoliciesByProject
            ?? Dictionary(uniqueKeysWithValues: projectIDs.map { id in
                (id, expectedEnabled)
            })
    }
}

struct ProjectGitExcludePolicyPreview: Equatable, Sendable {
    let change: ProjectGitExcludePolicyChange
    let probe: GitExcludeProbe
}

enum ProjectBindingExecutionOperation: Equatable, Sendable {
    case create(ProjectLinkCreate)
    case remove(ProjectLinkRemove)
    case retarget(ProjectLinkRetarget)

    var linkPath: String {
        switch self {
        case let .create(operation): operation.linkPath
        case let .remove(operation): operation.linkPath
        case let .retarget(operation): operation.linkPath
        }
    }

    var projectID: UUID {
        switch self {
        case let .create(operation): operation.key.projectID
        case let .remove(operation): operation.projectID
        case let .retarget(operation): operation.key.projectID
        }
    }
}

enum ProjectBindingExecutionSkipReason: Equatable, Sendable {
    case previewStale
    case projectUnavailable(BoundProjectIssue)
    case unsafePath
    case filesystemChanged
    case ledgerChanged
}

struct ProjectBindingExecutionSkip: Equatable, Sendable {
    let operation: ProjectBindingExecutionOperation
    let reason: ProjectBindingExecutionSkipReason
}

enum ProjectBindingFailureRecovery: Equatable, Sendable {
    case none
    case compensated
    case unresolvedDebt(ledgerID: UUID, compensationFailure: String)
    case unpersistedDebt(
        attemptedLedgerID: UUID,
        compensationFailure: String,
        persistenceFailure: String
    )
}

struct ProjectBindingExecutionFailure: Equatable, Sendable {
    let operation: ProjectBindingExecutionOperation
    let message: String
    let recovery: ProjectBindingFailureRecovery
}

struct ProjectGitExcludeExecution: Equatable, Sendable {
    let projectID: UUID
    let edit: GitExcludeEdit?
    let result: GitExcludeExecutionResult
}

struct ProjectBindingExecutionReport: Equatable, Sendable {
    let succeeded: [ProjectBindingExecutionOperation]
    let skipped: [ProjectBindingExecutionSkip]
    let failed: [ProjectBindingExecutionFailure]
    let gitExcludeResults: [ProjectGitExcludeExecution]
    let postExecutionChangeSet: ProjectBindingChangeSet?
    let postExecutionProbeFailure: String?
    var configResults: [ProjectNativeConfigResult] = []
}

struct ProjectBindingExecutionHooks {
    var beforeRevalidation: (ProjectBindingExecutionOperation) -> Void = { _ in }
    var beforeFilesystemMutation: (ProjectBindingExecutionOperation) -> Void = { _ in }
    var beforeUnownedFilesystemMutation: (ProjectUnownedLinkRemovalPreview) -> Void = { _ in }
    var beforeCompensation: (ProjectBindingExecutionOperation) throws -> Void = { _ in }
    var beforeGitExcludeRevalidation: (GitExcludeEdit) -> Void = { _ in }
    var gitExcludeHooks = GitExcludeServiceHooks()
    var saveModelContext: (ModelContext, ProjectBindingSavePoint) throws -> Void = { context, _ in
        try context.save()
    }
}

enum ProjectBindingSavePoint: Equatable, Sendable {
    case bindingIntent(UUID)
    case collectionMembers(UUID)
    case removeBindingIntents([UUID])
    case deleteCollection(UUID)
    case librarySkillMembership(String)
    case forceForget([UUID])
    case retryDebt([UUID])
    case dismissDebt([UUID])
    case pruneProjects([UUID])
    case createLedger(UUID)
    case removeLedger(UUID)
    case retargetLedger(UUID)
    case unresolvedDebt(UUID)
    case projectGitExcludePolicy(UUID)
}

struct ProjectBindingIntentProjection: Equatable, Sendable {
    static let current = ProjectBindingIntentProjection()

    let excludedBindings: [ProjectBindingIntentSnapshot]
    let collectionMemberChanges: [ProjectCollectionMemberProjection]
    let managedLinkStateChanges: [ProjectManagedLinkStateProjection]
    let operationLinkPaths: [String]?
    let affectedProjectIDs: [UUID]?
    let operationSelection: ProjectBindingOperationSelection

    init(
        excludedBindings: [ProjectBindingIntentSnapshot] = [],
        collectionMemberChanges: [ProjectCollectionMemberProjection] = [],
        managedLinkStateChanges: [ProjectManagedLinkStateProjection] = [],
        operationLinkPaths: [String]? = nil,
        affectedProjectIDs: [UUID]? = nil,
        operationSelection: ProjectBindingOperationSelection = .all
    ) {
        self.excludedBindings = excludedBindings
        self.collectionMemberChanges = collectionMemberChanges
        self.managedLinkStateChanges = managedLinkStateChanges
        self.operationLinkPaths = operationLinkPaths.map {
            Array(Set($0.map {
                URL(fileURLWithPath: $0).standardizedFileURL.path
            })).sorted()
        }
        self.affectedProjectIDs = affectedProjectIDs.map {
            Array(Set($0)).sorted { $0.uuidString < $1.uuidString }
        }
        self.operationSelection = operationSelection
    }
}

enum ProjectBindingOperationSelection: Equatable, Sendable {
    case all
    case reapplyOnly
    case removalsOnly
}

struct ProjectCollectionMemberProjection: Equatable, Sendable {
    let collectionID: UUID
    let expectedMemberSkillIDs: [String]
    let desiredMemberSkillIDs: [String]
}

struct ProjectManagedLinkStateProjection: Equatable, Sendable {
    let ledgerID: UUID
    let expectedCleanupState: String
    let desiredCleanupState: String
}

struct ProjectCollectionMemberChangePreview: Equatable, Sendable {
    let collectionID: UUID
    let expectedMemberSkillIDs: [String]
    let desiredMemberSkillIDs: [String]
    let affectedBindings: [ProjectBindingIntentSnapshot]
    let affectedProjectIDs: [UUID]
    let executionProjection: ProjectBindingIntentProjection
    let changeSet: ProjectBindingChangeSet
}

enum ProjectCollectionMemberChangeChoice: Equatable, Sendable {
    case apply
    case later
}

struct ProjectCollectionMemberChangeResult: Equatable, Sendable {
    let saved: Bool
    let executionReport: ProjectBindingExecutionReport?
}

struct ProjectBindingRemovalPreview: Equatable, Sendable {
    let bindings: [ProjectBindingIntentSnapshot]
    let affectedProjectIDs: [UUID]
    let candidateLedgerIDs: [UUID]
    let executionProjection: ProjectBindingIntentProjection
    let changeSet: ProjectBindingChangeSet
}

struct ProjectCollectionDeletionPreview: Equatable, Sendable {
    let collectionID: UUID
    let expectedName: String
    let expectedMemberSkillIDs: [String]
    let expectedMountedAgentIDs: [String]
    let globalMountReaderImpacts: [GlobalMountReaderImpactPreview]
    let removal: ProjectBindingRemovalPreview
}

struct ProjectLibrarySkillDeletionPreview: Equatable, Sendable {
    let skillID: String
    let legacySkillID: String
    let affectedCollectionIDs: [UUID]
    let affectedProjectIDs: [UUID]
    let affectedBindings: [ProjectBindingIntentSnapshot]
    let expectedMembersByCollection: [UUID: [String]]
    let desiredMembersByCollection: [UUID: [String]]
    let executionProjection: ProjectBindingIntentProjection
    let candidateLedgerIDs: [UUID]
    let candidateLedgers: [ManagedProjectLinkSnapshot]
    let affectedLedgers: [ManagedProjectLinkSnapshot]
    let changeSet: ProjectBindingChangeSet
}

struct ProjectBindingDebtPreview: Equatable, Sendable {
    let ledgers: [ManagedProjectLinkSnapshot]
    let executionProjection: ProjectBindingIntentProjection
    let changeSet: ProjectBindingChangeSet
}

struct ProjectBindingBatchPreview: Equatable, Sendable {
    let executionProjection: ProjectBindingIntentProjection
    let changeSet: ProjectBindingChangeSet
}

enum ProjectBindingLifecycleFinalization: Equatable, Sendable {
    case finalized
    case blocked
}

struct ProjectBindingLifecycleResult: Equatable, Sendable {
    let finalization: ProjectBindingLifecycleFinalization
    let executionReport: ProjectBindingExecutionReport?
}

struct ProjectUnownedLinkRemovalPreview: Equatable, Sendable {
    let projectID: UUID
    let destinationID: String
    let linkPath: String
    let rawTargetPath: String
}

enum ProjectUnownedLinkRemovalResult: Equatable, Sendable {
    case removed
    case skipped(ProjectBindingExecutionSkipReason)
    case failed(String)
}

enum ProjectBindingExecutionError: Error, Equatable, LocalizedError {
    case bindingAlreadyExists(UUID)
    case bindingSetChanged
    case projectNotFound(UUID)
    case proposedProjectChanged(UUID)
    case collectionNotFound(UUID)
    case collectionChanged(UUID)
    case collectionMembersChanged(UUID)
    case debtSetChanged
    case gitExcludePolicyChanged(UUID)
    case gitExcludePolicyMustBeChangedAtProjectLevel(UUID)

    var errorDescription: String? {
        switch self {
        case let .bindingAlreadyExists(id):
            String(localized: "Project Binding \(id.uuidString) is already persisted.")
        case .bindingSetChanged:
            String(localized: "The selected Project Bindings changed after preview.")
        case let .projectNotFound(id):
            String(localized: "Project \(id.uuidString) is no longer persisted.")
        case let .proposedProjectChanged(id):
            String(localized: "Project \(id.uuidString) changed after preview. Choose the Project again.")
        case let .collectionNotFound(id):
            String(localized: "Collection \(id.uuidString) is no longer persisted.")
        case let .collectionChanged(id):
            String(localized: "Collection \(id.uuidString) changed after preview.")
        case let .collectionMembersChanged(id):
            String(localized: "Collection \(id.uuidString) members changed after preview.")
        case .debtSetChanged:
            String(localized: "The selected unresolved links changed after preview.")
        case let .gitExcludePolicyChanged(id):
            String(localized: "Project \(id.uuidString) Git exclude policy changed after preview.")
        case let .gitExcludePolicyMustBeChangedAtProjectLevel(id):
            String(localized: "Project \(id.uuidString) already has Bindings; change Git exclusions at Project level.")
        }
    }
}

private struct ManagedProjectLinkDebtDraft {
    let id: UUID
    let projectID: UUID
    let destinationID: String
    let skillID: String
    let linkPath: String
    let lastWrittenTargetPath: String
}

private struct ProjectBindingDestinationHandle {
    let directoryFD: Int32
    let destinationPath: String
    let linkName: String
}

private struct ProjectBindingCurrentExecutionState {
    let graph: ExpectedProjectGraph
    let changeSet: ProjectBindingChangeSet
    let projectRecords: [BoundProjectRecord]
    let projectValidations: [UUID: Result<BoundProjectSnapshot, BoundProjectIssue>]
    let ledgerRecords: [ManagedProjectLinkRecord]
    let disk: ProjectBindingDiskSnapshot
}

private enum ProjectGitExcludeDesiredMode {
    case none
    case planned
    case actual
}

private enum ProjectBindingApplicationResult {
    case succeeded
    case skipped(ProjectBindingExecutionSkipReason)
}

private enum ProjectBindingMutationError: Error, LocalizedError {
    case postconditionFailed(String)
    case unsafePath(String)
    case filesystemChanged(String)

    var errorDescription: String? {
        switch self {
        case let .postconditionFailed(path):
            String(localized: "The filesystem did not match the expected result at \(path).")
        case let .unsafePath(path):
            String(localized: "The verified Destination path changed at \(path).")
        case let .filesystemChanged(path):
            String(localized: "The filesystem changed at \(path).")
        }
    }
}

private struct ProjectBindingOperationFailure: Error {
    let message: String
    let recovery: ProjectBindingFailureRecovery
}

private extension ProjectBindingChangeSet {
    func contains(_ operation: ProjectBindingExecutionOperation) -> Bool {
        switch operation {
        case let .create(create): linksToCreate.contains(create)
        case let .remove(remove): linksToRemove.contains(remove)
        case let .retarget(retarget): linksToRetarget.contains(retarget)
        }
    }
}

struct ProjectBindingPlannerInput: Sendable {
    let graph: ExpectedProjectGraph
    let disk: ProjectBindingDiskSnapshot
    let managedLinks: [ManagedProjectLinkSnapshot]
    let readerOutcomes: [ProjectBindingReaderOutcome]

    init(
        graph: ExpectedProjectGraph,
        disk: ProjectBindingDiskSnapshot,
        managedLinks: [ManagedProjectLinkSnapshot],
        readerOutcomes: [ProjectBindingReaderOutcome] = []
    ) {
        self.graph = graph
        self.disk = disk
        self.managedLinks = managedLinks
        self.readerOutcomes = readerOutcomes
    }
}

enum ProjectBindingService {
    static func buildExpectedGraph(_ input: ProjectBindingGraphInput) -> ExpectedProjectGraph {
        let projectsByID = firstValues(input.projects, identifiedBy: \.id)
        let collectionsByID = firstValues(input.collections, identifiedBy: \.id)
        var candidates: [ExpectedProjectLinkKey: [ExpectedCandidate]] = [:]
        var conflicts: [ProjectBindingConflict] = []
        var unavailable: [UUID: UnavailableAccumulator] = [:]

        for binding in input.bindings.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            guard let project = projectsByID[binding.projectID] else {
                unavailable[binding.projectID, default: .init(reason: .missingRecord)]
                    .bindingIDs.insert(binding.id)
                continue
            }
            guard case let .available(projectSnapshot) = project.availability else {
                if case let .unavailable(issue) = project.availability {
                    unavailable[binding.projectID, default: .init(reason: .validationFailed(issue))]
                        .bindingIDs.insert(binding.id)
                }
                continue
            }
            guard let collection = collectionsByID[binding.collectionID] else {
                conflicts.append(ProjectBindingConflict(
                    projectID: binding.projectID,
                    bindingIDs: [binding.id],
                    destinationIDs: binding.destinationIDs.sorted(),
                    skillIDs: [],
                    linkPath: nil,
                    kind: .missingCollection(binding.collectionID)
                ))
                continue
            }

            let resolution = CollectionSupport.resolveMemberIDs(
                collection.memberSkillIDs,
                skills: input.skills
            )
            for missingID in resolution.missingIDs {
                conflicts.append(ProjectBindingConflict(
                    projectID: binding.projectID,
                    bindingIDs: [binding.id],
                    destinationIDs: binding.destinationIDs.sorted(),
                    skillIDs: [missingID],
                    linkPath: nil,
                    kind: .missingSkill(missingID)
                ))
            }

            let projectRoot = URL(fileURLWithPath: projectSnapshot.resolvedPath)
                .standardizedFileURL
            let qualifiedDestinations = firstValues(
                input.compatibility.stableProjectDestinations(
                    projectURL: projectRoot,
                    homeURL: input.homeURL
                ),
                identifiedBy: \.definition.id
            )

            // `native:<harness>` writes config, not links; ProjectNativeConfigPlanner owns it.
            for destinationID in binding.destinationIDs.sorted() where !NativeProjectDestination.isNative(destinationID) {
                guard let destination = qualifiedDestinations[destinationID] else {
                    conflicts.append(ProjectBindingConflict(
                        projectID: binding.projectID,
                        bindingIDs: [binding.id],
                        destinationIDs: [destinationID],
                        skillIDs: resolution.members.map(\.persistenceID).sorted(),
                        linkPath: nil,
                        kind: .unsupportedDestination(destinationID)
                    ))
                    continue
                }

                let destinationURL = destination.destinationURL
                    .standardizedFileURL
                let physicalDestinationURL = resolvingExistingAncestors(destinationURL)
                for skill in resolution.members {
                    let linkName = SymlinkInstaller.sanitize(skill.name)
                    let canonicalCandidate = ActivationService.canonicalPath(
                        for: skill,
                        canonicalDir: input.canonicalLibraryURL
                    ).standardizedFileURL
                    let sourceIdentity: String
                    if skill.canonicalPath == nil {
                        sourceIdentity = "unresolved-skill:\(skill.persistenceID)@\(canonicalCandidate.path)"
                    } else {
                        sourceIdentity = canonicalCandidate.resolvingSymlinksInPath().path
                    }
                    let key = ExpectedProjectLinkKey(
                        projectID: binding.projectID,
                        physicalDestinationPath: physicalDestinationURL.path,
                        linkName: linkName
                    )
                    candidates[key, default: []].append(ExpectedCandidate(
                        bindingID: binding.id,
                        destinationID: destinationID,
                        skillID: skill.persistenceID,
                        canonicalSourceURL: canonicalCandidate,
                        sourceIdentity: sourceIdentity,
                        projectRootURL: projectRoot,
                        volumeSupportsCaseSensitiveNames: projectSnapshot.volumeSupportsCaseSensitiveNames
                    ))
                }
            }
        }

        var links: [ExpectedProjectLink] = []
        for key in candidates.keys.sorted() {
            let group = candidates[key, default: []]
            let groupedSources = Dictionary(grouping: group) {
                $0.sourceIdentity
            }
            if groupedSources.count > 1 {
                let allBindingIDs = Set(group.map(\.bindingID)).sorted(by: uuidLess)
                let allDestinationIDs = Set(group.map(\.destinationID)).sorted()
                let allSkillIDs = Set(group.map(\.skillID)).sorted()
                let sources = groupedSources.keys.sorted()
                for bindingID in allBindingIDs {
                    conflicts.append(ProjectBindingConflict(
                        projectID: key.projectID,
                        bindingIDs: [bindingID],
                        destinationIDs: allDestinationIDs,
                        skillIDs: allSkillIDs,
                        linkPath: URL(fileURLWithPath: key.physicalDestinationPath)
                            .appendingPathComponent(key.linkName).path,
                        kind: .differentCanonicalSources(sources)
                    ))
                }
                continue
            }

            guard let first = group.first else { continue }
            links.append(ExpectedProjectLink(
                key: key,
                projectRootURL: first.projectRootURL,
                linkURL: URL(fileURLWithPath: key.physicalDestinationPath)
                    .appendingPathComponent(key.linkName),
                canonicalSourceURL: first.canonicalSourceURL,
                bindingIDs: Set(group.map(\.bindingID)).sorted(by: uuidLess),
                destinationIDs: Set(group.map(\.destinationID)).sorted(),
                skillIDs: Set(group.map(\.skillID)).sorted(),
                volumeSupportsCaseSensitiveNames: group.allSatisfy {
                    $0.volumeSupportsCaseSensitiveNames
                }
            ))
        }

        let unavailableProjects = unavailable.map { projectID, value in
            ProjectBindingUnavailableProject(
                projectID: projectID,
                bindingIDs: value.bindingIDs.sorted(by: uuidLess),
                reason: value.reason
            )
        }.sorted { $0.projectID.uuidString < $1.projectID.uuidString }

        return ExpectedProjectGraph(
            links: links.sorted { $0.key < $1.key },
            conflicts: conflicts.sorted(by: conflictLess),
            unavailableProjects: unavailableProjects
        )
    }

    static func plan(_ input: ProjectBindingPlannerInput) -> ProjectBindingChangeSet {
        let ledgerGroups = Dictionary(grouping: input.managedLinks) {
            LedgerPathKey(projectID: $0.projectID, path: standardizedPath($0.linkPath))
        }
        var consumedLedgerIDs = Set<UUID>()
        var creates: [ProjectLinkCreate] = []
        var removes: [ProjectLinkRemove] = []
        var retargets: [ProjectLinkRetarget] = []
        var conflicts = input.graph.conflicts
        var unresolved: [UnresolvedOwnedProjectLink] = []
        let unavailableReasons = Dictionary(uniqueKeysWithValues: input.graph.unavailableProjects.map {
            ($0.projectID, $0.reason)
        })
        let incompleteProjectIDs = Set<UUID>(input.graph.conflicts.compactMap { conflict -> UUID? in
            guard let projectID = conflict.projectID,
                  conflict.kind.preventsStaleRemoval
            else { return nil }
            return projectID
        })
        let conflictedLedgerKeys = Set<LedgerPathKey>(input.graph.conflicts.compactMap { conflict in
            guard case .differentCanonicalSources = conflict.kind,
                  let projectID = conflict.projectID,
                  let linkPath = conflict.linkPath
            else { return nil }
            return LedgerPathKey(projectID: projectID, path: standardizedPath(linkPath))
        })

        for link in input.graph.links {
            let ledgerKey = LedgerPathKey(
                projectID: link.key.projectID,
                path: link.linkURL.standardizedFileURL.path
            )
            let ledgers = ledgerGroups[ledgerKey, default: []].sorted { $0.id.uuidString < $1.id.uuidString }
            for ledger in ledgers {
                consumedLedgerIDs.insert(ledger.id)
            }
            if ledgers.count > 1 {
                let ids = ledgers.map(\.id)
                for ledger in ledgers {
                    unresolved.append(unresolvedLink(
                        ledger,
                        reason: .duplicateLedgerRecords(ids)
                    ))
                }
                continue
            }
            let ledger = ledgers.first
            if let ledger, let debt = debtReason(for: ledger) {
                unresolved.append(unresolvedLink(ledger, reason: debt))
                continue
            }

            let sourcePath = link.canonicalSourceURL.standardizedFileURL.path
            switch input.disk.canonicalSources[sourcePath] ?? .missing {
            case .available:
                break
            case .missing:
                conflicts.append(physicalConflict(link, kind: .canonicalSourceMissing(sourcePath)))
                continue
            case let .unavailable(reason):
                conflicts.append(physicalConflict(link, kind: .canonicalSourceUnavailable(reason)))
                continue
            }

            let actual = observation(for: link, disk: input.disk)
            switch actual {
            case .missing:
                creates.append(createOperation(link, existingLedgerID: ledger?.id))
            case let .symbolicLink(rawTargetPath):
                if let ledger {
                    guard rawTargetPath == ledger.lastWrittenTargetPath else {
                        unresolved.append(unresolvedLink(ledger, reason: .changedExternally))
                        continue
                    }
                    // Owned link: resolved equivalence (plan §1.6). After an import the old target
                    // is a back-link to the expected directory.
                    if rawTarget(rawTargetPath, at: link.linkURL, pointsTo: link.canonicalSourceURL, resolvingLinks: true) {
                        continue
                    }
                    retargets.append(ProjectLinkRetarget(
                        ledgerID: ledger.id,
                        ledgerDestinationID: ledger.destinationID,
                        ledgerSkillID: ledger.skillID,
                        key: link.key,
                        linkPath: link.linkURL.path,
                        oldRawTargetPath: rawTargetPath,
                        newTargetPath: link.canonicalSourceURL.path,
                        bindingIDs: link.bindingIDs,
                        destinationIDs: link.destinationIDs,
                        skillIDs: link.skillIDs
                    ))
                } else if rawTarget(rawTargetPath, at: link.linkURL, pointsTo: link.canonicalSourceURL) {
                    conflicts.append(physicalConflict(link, kind: .unownedCanonicalLink))
                } else {
                    conflicts.append(physicalConflict(
                        link,
                        kind: .wrongSourceSymlink(rawTargetPath: rawTargetPath)
                    ))
                }
            case .realObject:
                if let ledger {
                    unresolved.append(unresolvedLink(ledger, reason: .replacedByRealObject))
                } else {
                    conflicts.append(physicalConflict(link, kind: .realObject))
                }
            case .destinationIsNotDirectory:
                conflicts.append(physicalConflict(link, kind: .destinationIsNotDirectory))
            case let .directoryNameCollision(names):
                conflicts.append(physicalConflict(link, kind: .directoryNameCollision(names)))
            case let .unavailable(reason):
                if let ledger {
                    unresolved.append(unresolvedLink(ledger, reason: .unavailable(reason)))
                } else {
                    conflicts.append(physicalConflict(link, kind: .destinationUnavailable(reason)))
                }
            }
        }

        for (key, ledgers) in ledgerGroups.sorted(by: { $0.key < $1.key }) {
            let remaining = ledgers
                .filter { !consumedLedgerIDs.contains($0.id) }
                .sorted { $0.id.uuidString < $1.id.uuidString }
            guard !remaining.isEmpty else { continue }
            if remaining.count > 1 {
                let ids = remaining.map(\.id)
                for ledger in remaining {
                    unresolved.append(unresolvedLink(
                        ledger,
                        reason: .duplicateLedgerRecords(ids)
                    ))
                }
                continue
            }
            let ledger = remaining[0]
            if conflictedLedgerKeys.contains(key) {
                unresolved.append(unresolvedLink(
                    ledger,
                    reason: .conflictedExpectedGraph
                ))
                continue
            }
            if let reason = unavailableReasons[ledger.projectID] {
                unresolved.append(unresolvedLink(
                    ledger,
                    reason: .projectUnavailable(reason)
                ))
                continue
            }
            if incompleteProjectIDs.contains(ledger.projectID) {
                unresolved.append(unresolvedLink(
                    ledger,
                    reason: .incompleteExpectedGraph
                ))
                continue
            }
            if let debt = debtReason(for: ledger) {
                unresolved.append(unresolvedLink(ledger, reason: debt))
                continue
            }

            switch input.disk.exactObjects[key.path] ?? .missing {
            case .missing:
                removes.append(ProjectLinkRemove(
                    ledgerID: ledger.id,
                    projectID: ledger.projectID,
                    destinationID: ledger.destinationID,
                    skillID: ledger.skillID,
                    linkPath: key.path,
                    expectedRawTargetPath: ledger.lastWrittenTargetPath,
                    observedRawTargetPath: nil,
                    linkWasMissing: true
                ))
            case let .symbolicLink(rawTargetPath):
                if rawTargetPath == ledger.lastWrittenTargetPath {
                    removes.append(ProjectLinkRemove(
                        ledgerID: ledger.id,
                        projectID: ledger.projectID,
                        destinationID: ledger.destinationID,
                        skillID: ledger.skillID,
                        linkPath: key.path,
                        expectedRawTargetPath: ledger.lastWrittenTargetPath,
                        observedRawTargetPath: rawTargetPath,
                        linkWasMissing: false
                    ))
                } else {
                    unresolved.append(unresolvedLink(ledger, reason: .changedExternally))
                }
            case .realFile, .directory:
                unresolved.append(unresolvedLink(ledger, reason: .replacedByRealObject))
            case let .unavailable(reason):
                unresolved.append(unresolvedLink(ledger, reason: .unavailable(reason)))
            }
        }

        return ProjectBindingChangeSet(
            linksToCreate: creates.sorted { $0.key < $1.key },
            linksToRemove: removes.sorted(by: removalLess),
            linksToRetarget: retargets.sorted { $0.key < $1.key },
            excludeEntriesToAdd: [],
            excludeEntriesToRemove: [],
            conflicts: conflicts.sorted(by: conflictLess),
            unavailableProjects: input.graph.unavailableProjects,
            unresolvedOwnedLinks: unresolved.sorted(by: unresolvedLess),
            readerOutcomes: input.readerOutcomes.sorted(by: readerOutcomeLess),
            gitExcludeProbes: []
        )
    }

    @MainActor
    static func confirmBindingAndExecute(
        _ preview: ProjectBindingConfirmationPreview,
        modelContext: ModelContext,
        skills: @escaping () -> [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) throws -> ProjectBindingExecutionReport {
        let records = try modelContext.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
        guard !records.contains(where: { $0.id == preview.intent.id }) else {
            throw ProjectBindingExecutionError.bindingAlreadyExists(preview.intent.id)
        }

        let projects = try modelContext.fetch(FetchDescriptor<BoundProjectRecord>())
        if let proposed = preview.proposedProject {
            guard proposed.id == preview.intent.projectID,
                  !projects.contains(where: { $0.id == proposed.id }),
                  BoundProjectSupport.inspectNewRoot(
                    at: URL(fileURLWithPath: proposed.snapshot.locatorPath),
                    existingProjects: projects
                  ) == .success(proposed.snapshot)
            else {
                throw ProjectBindingExecutionError.proposedProjectChanged(proposed.id)
            }
            modelContext.insert(proposed.makeRecord())
        }

        if let change = preview.projectPolicyChange {
            guard preview.proposedProject == nil else {
                throw ProjectBindingExecutionError.gitExcludePolicyChanged(change.projectID)
            }
            guard let project = projects.first(where: { $0.id == change.projectID }) else {
                throw ProjectBindingExecutionError.projectNotFound(change.projectID)
            }
            let currentBindingIDs = records.filter { $0.projectID == change.projectID }
                .map(\.id)
                .sorted(by: uuidLess)
            let expectedExistingIDs = change.affectedBindingIDs
                .filter { $0 != preview.intent.id }
                .sorted(by: uuidLess)
            guard project.manageGitExclude == change.expectedEnabled,
                  currentBindingIDs == expectedExistingIDs,
                  change.projectID == preview.intent.projectID,
                  change.affectedProjectIDs == [project.id],
                  change.expectedPoliciesByProject == [
                      project.id: change.expectedEnabled,
                  ]
            else {
                throw ProjectBindingExecutionError.gitExcludePolicyChanged(change.projectID)
            }
            project.manageGitExclude = change.desiredEnabled
        }

        let binding = preview.intent.makeRecord()
        modelContext.insert(binding)
        do {
            try hooks.saveModelContext(modelContext, .bindingIntent(preview.intent.id))
        } catch {
            modelContext.rollback()
            throw error
        }

        return execute(
            preview.changeSet,
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: ProjectBindingIntentProjection(
                affectedProjectIDs: [preview.intent.projectID]
            ),
            hooks: hooks
        )
    }

    @MainActor
    static func execute(
        _ preview: ProjectBindingChangeSet,
        modelContext: ModelContext,
        skills: @escaping () -> [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        intentProjection: ProjectBindingIntentProjection = .current,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) -> ProjectBindingExecutionReport {
        let operations = preview.linksToCreate.map(ProjectBindingExecutionOperation.create)
            + preview.linksToRetarget.map(ProjectBindingExecutionOperation.retarget)
            + preview.linksToRemove.map(ProjectBindingExecutionOperation.remove)
        var succeeded: [ProjectBindingExecutionOperation] = []
        var skipped: [ProjectBindingExecutionSkip] = []
        var failed: [ProjectBindingExecutionFailure] = []
        var gitExcludeResults: [ProjectGitExcludeExecution] = []
        let authorizedUnresolvedLedgerIDs = Set(
            intentProjection.managedLinkStateChanges.compactMap { change in
                change.expectedCleanupState == ManagedProjectLinkCleanupState.unresolved.rawValue
                    && change.desiredCleanupState == ManagedProjectLinkCleanupState.active.rawValue
                    ? change.ledgerID
                    : nil
            }
        )

        for operation in operations {
            hooks.beforeRevalidation(operation)
            do {
                let state = try currentExecutionState(
                    modelContext: modelContext,
                    skills: skills(),
                    compatibility: compatibility,
                    canonicalLibraryURL: canonicalLibraryURL,
                    homeURL: homeURL,
                    fileManager: fileManager,
                    intentProjection: intentProjection
                )
                guard state.changeSet.contains(operation) else {
                    skipped.append(.init(operation: operation, reason: .previewStale))
                    continue
                }

                let projectValidation = currentProjectValidation(
                    operation.projectID,
                    projectRecords: state.projectRecords
                )
                guard case let .success(projectSnapshot) = projectValidation else {
                    let issue: BoundProjectIssue
                    if case let .failure(currentIssue) = projectValidation {
                        issue = currentIssue
                    } else {
                        issue = .projectUnavailable
                    }
                    skipped.append(.init(
                        operation: operation,
                        reason: .projectUnavailable(issue)
                    ))
                    continue
                }
                guard operationPathIsStillSafe(
                    operation,
                    state: state,
                    projectSnapshot: projectSnapshot,
                    compatibility: compatibility,
                    homeURL: homeURL
                ) else {
                    skipped.append(.init(operation: operation, reason: .unsafePath))
                    continue
                }
                hooks.beforeFilesystemMutation(operation)

                let result = try apply(
                    operation,
                    state: state,
                    projectSnapshot: projectSnapshot,
                    modelContext: modelContext,
                    fileManager: fileManager,
                    authorizedUnresolvedLedgerIDs: authorizedUnresolvedLedgerIDs,
                    hooks: hooks
                )
                switch result {
                case .succeeded:
                    succeeded.append(operation)
                case let .skipped(reason):
                    skipped.append(.init(operation: operation, reason: reason))
                }
            } catch let failure as ProjectBindingOperationFailure {
                failed.append(.init(
                    operation: operation,
                    message: failure.message,
                    recovery: failure.recovery
                ))
            } catch let error as ProjectBindingMutationError {
                switch error {
                case .unsafePath:
                    skipped.append(.init(operation: operation, reason: .unsafePath))
                case .filesystemChanged:
                    skipped.append(.init(operation: operation, reason: .filesystemChanged))
                case .postconditionFailed:
                    failed.append(.init(
                        operation: operation,
                        message: error.localizedDescription,
                        recovery: .none
                    ))
                }
            } catch {
                failed.append(.init(
                    operation: operation,
                    message: error.localizedDescription,
                    recovery: .none
                ))
            }
        }

        let configResults = ProjectNativeConfigPlanner.execute(
            preview.configOperations,
            freshPlan: {
                try currentExecutionState(
                    modelContext: modelContext,
                    skills: skills(),
                    compatibility: compatibility,
                    canonicalLibraryURL: canonicalLibraryURL,
                    homeURL: homeURL,
                    fileManager: fileManager,
                    intentProjection: intentProjection
                ).changeSet.configOperations
            },
            modelContext: modelContext,
            skills: skills()
        )

        for previewProbe in preview.gitExcludeProbes where gitExcludeProbeRequiresReport(
            previewProbe
        ) {
            if let edit = previewProbe.edit {
                hooks.beforeGitExcludeRevalidation(edit)
            }
            let result: GitExcludeExecutionResult
            do {
                let state = try currentExecutionState(
                    modelContext: modelContext,
                    skills: skills(),
                    compatibility: compatibility,
                    canonicalLibraryURL: canonicalLibraryURL,
                    homeURL: homeURL,
                    fileManager: fileManager,
                    intentProjection: intentProjection,
                    gitExcludeMode: .actual
                )
                guard let freshProbe = state.changeSet.gitExcludeProbes.first(where: {
                    $0.projectID == previewProbe.projectID
                }) else {
                    result = .skipped(.gitUnavailable(String(localized: "Project Git exclude state is unavailable.")))
                    gitExcludeResults.append(.init(
                        projectID: previewProbe.projectID,
                        edit: previewProbe.edit,
                        result: result
                    ))
                    continue
                }
                if freshProbe.state == .inSync {
                    result = .applied
                } else if let freshEdit = freshProbe.edit,
                          let previewEdit = previewProbe.edit,
                          gitExcludeEdit(freshEdit, isAuthorizedBy: previewEdit) {
                    result = GitExcludeService.execute(
                        freshEdit,
                        projectValidation: state.projectValidations[freshEdit.projectID]
                            ?? .failure(.projectUnavailable),
                        fileManager: fileManager,
                        hooks: hooks.gitExcludeHooks
                    )
                } else {
                    result = .skipped(freshProbe.state)
                }
            } catch {
                result = .failed(error.localizedDescription)
            }
            gitExcludeResults.append(.init(
                projectID: previewProbe.projectID,
                edit: previewProbe.edit,
                result: result
            ))
        }

        let postExecutionChangeSet: ProjectBindingChangeSet?
        let postExecutionProbeFailure: String?
        do {
            let state = try currentExecutionState(
                modelContext: modelContext,
                skills: skills(),
                compatibility: compatibility,
                canonicalLibraryURL: canonicalLibraryURL,
                homeURL: homeURL,
                fileManager: fileManager,
                intentProjection: intentProjection,
                gitExcludeMode: .actual
            )
            postExecutionChangeSet = state.changeSet
            postExecutionProbeFailure = nil
        } catch {
            postExecutionChangeSet = nil
            postExecutionProbeFailure = error.localizedDescription
        }

        return ProjectBindingExecutionReport(
            succeeded: succeeded,
            skipped: skipped,
            failed: failed,
            gitExcludeResults: gitExcludeResults,
            postExecutionChangeSet: postExecutionChangeSet,
            postExecutionProbeFailure: postExecutionProbeFailure,
            configResults: configResults
        )
    }

    static func unownedLinkRemovalPreview(
        projectID: UUID,
        destinationID: String,
        linkPath: String,
        changeSet: ProjectBindingChangeSet,
        disk: ProjectBindingDiskSnapshot
    ) -> ProjectUnownedLinkRemovalPreview? {
        let standardizedLinkPath = standardizedPath(linkPath)
        guard changeSet.conflicts.contains(where: { conflict in
            conflict.projectID == projectID
                && conflict.destinationIDs.contains(destinationID)
                && conflict.linkPath.map(standardizedPath) == standardizedLinkPath
                && conflict.kind == .unownedCanonicalLink
        }),
        case let .symbolicLink(rawTargetPath)? = disk.exactObjects[standardizedLinkPath]
        else { return nil }
        return ProjectUnownedLinkRemovalPreview(
            projectID: projectID,
            destinationID: destinationID,
            linkPath: standardizedLinkPath,
            rawTargetPath: rawTargetPath
        )
    }

    @MainActor
    static func unownedLinkRemovalPreview(
        projectID: UUID,
        destinationID: String,
        linkPath: String,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> ProjectUnownedLinkRemovalPreview? {
        let state = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: .current
        )
        return unownedLinkRemovalPreview(
            projectID: projectID,
            destinationID: destinationID,
            linkPath: linkPath,
            changeSet: state.changeSet,
            disk: state.disk
        )
    }

    @MainActor
    static func removeSelectedUnownedLink(
        _ preview: ProjectUnownedLinkRemovalPreview,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) -> ProjectUnownedLinkRemovalResult {
        do {
            let state = try currentExecutionState(
                modelContext: modelContext,
                skills: skills,
                compatibility: compatibility,
                canonicalLibraryURL: canonicalLibraryURL,
                homeURL: homeURL,
                fileManager: fileManager,
                intentProjection: .current
            )
            let standardizedLinkPath = standardizedPath(preview.linkPath)
            guard state.changeSet.conflicts.contains(where: { conflict in
                conflict.projectID == preview.projectID
                    && conflict.destinationIDs.contains(preview.destinationID)
                    && conflict.linkPath.map(standardizedPath) == standardizedLinkPath
                    && conflict.kind == .unownedCanonicalLink
            }),
            !state.ledgerRecords.contains(where: {
                $0.projectID == preview.projectID
                    && standardizedPath($0.linkPath) == standardizedLinkPath
            }) else {
                return .skipped(.previewStale)
            }
            let validation = currentProjectValidation(
                preview.projectID,
                projectRecords: state.projectRecords
            )
            guard case let .success(projectSnapshot) = validation else {
                if case let .failure(issue) = validation {
                    return .skipped(.projectUnavailable(issue))
                }
                return .skipped(.projectUnavailable(.projectUnavailable))
            }
            guard pathIsInsideCurrentDestination(
                standardizedLinkPath,
                destinationIDs: [preview.destinationID],
                projectSnapshot: projectSnapshot,
                compatibility: compatibility,
                homeURL: homeURL
            ), rawTargetIsInsideLibrary(
                preview.rawTargetPath,
                linkPath: standardizedLinkPath,
                libraryRoot: canonicalLibraryURL
            ) || rawTargetIsInsideLibrary(
                preview.rawTargetPath,
                linkPath: standardizedLinkPath,
                libraryRoot: AgentRegistry.librarySkillsDir(home: homeURL)
            ) else {
                return .skipped(.unsafePath)
            }

            hooks.beforeUnownedFilesystemMutation(preview)
            let outcome = try withVerifiedDestination(
                linkPath: standardizedLinkPath,
                projectSnapshot: projectSnapshot,
                projectID: preview.projectID,
                projectRecords: state.projectRecords,
                createDestinationIfMissing: false
            ) { handle -> ProjectUnownedLinkRemovalResult in
                guard inspectObject(handle) == .symbolicLink(rawTargetPath: preview.rawTargetPath) else {
                    return .skipped(.filesystemChanged)
                }
                try removeExactSymlink(handle, rawTargetPath: preview.rawTargetPath)
                return .removed
            }
            return outcome
        } catch ProjectBindingMutationError.unsafePath {
            return .skipped(.unsafePath)
        } catch ProjectBindingMutationError.filesystemChanged {
            return .skipped(.filesystemChanged)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    @MainActor
    static func bindingConfirmationPreview(
        intent: ProjectBindingIntentSnapshot,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        manageGitExclude: Bool? = nil,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> ProjectBindingConfirmationPreview {
        let existing = try modelContext.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
        guard !existing.contains(where: { $0.id == intent.id }) else {
            throw ProjectBindingExecutionError.bindingAlreadyExists(intent.id)
        }
        let projects = try modelContext.fetch(FetchDescriptor<BoundProjectRecord>())
        guard let project = projects.first(where: { $0.id == intent.projectID }) else {
            throw ProjectBindingExecutionError.projectNotFound(intent.projectID)
        }
        let projectBindings = existing.filter { $0.projectID == intent.projectID }
        if !projectBindings.isEmpty,
           let manageGitExclude,
           manageGitExclude != project.manageGitExclude {
            throw ProjectBindingExecutionError.gitExcludePolicyMustBeChangedAtProjectLevel(
                intent.projectID
            )
        }
        let desiredPolicy = projectBindings.isEmpty
            ? manageGitExclude ?? project.manageGitExclude
            : project.manageGitExclude
        let policyChange: ProjectGitExcludePolicyChange?
        if desiredPolicy != project.manageGitExclude {
            policyChange = ProjectGitExcludePolicyChange(
                projectID: project.id,
                expectedEnabled: project.manageGitExclude,
                desiredEnabled: desiredPolicy,
                affectedBindingIDs: [intent.id]
            )
        } else {
            policyChange = nil
        }
        let bindingProjection = ProjectBindingIntentProjection(
            affectedProjectIDs: [intent.projectID]
        )
        let state = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: bindingProjection,
            gitExcludeMode: .planned,
            additionalBindings: [intent],
            projectPolicyOverrides: [project.id: desiredPolicy]
        )
        return ProjectBindingConfirmationPreview(
            intent: intent,
            changeSet: state.changeSet,
            projectPolicyChange: policyChange
        )
    }

    @MainActor
    static func bindingConfirmationPreview(
        intent: ProjectBindingIntentSnapshot,
        proposedProject: ProposedBoundProject,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> ProjectBindingConfirmationPreview {
        guard intent.projectID == proposedProject.id else {
            throw ProjectBindingExecutionError.projectNotFound(intent.projectID)
        }
        let bindings = try modelContext.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
        guard !bindings.contains(where: { $0.id == intent.id }) else {
            throw ProjectBindingExecutionError.bindingAlreadyExists(intent.id)
        }
        let projects = try modelContext.fetch(FetchDescriptor<BoundProjectRecord>())
        guard !projects.contains(where: { $0.id == proposedProject.id }),
              BoundProjectSupport.inspectNewRoot(
                at: URL(fileURLWithPath: proposedProject.snapshot.locatorPath),
                existingProjects: projects
              ) == .success(proposedProject.snapshot)
        else {
            throw ProjectBindingExecutionError.proposedProjectChanged(proposedProject.id)
        }
        let projection = ProjectBindingIntentProjection(
            affectedProjectIDs: [proposedProject.id]
        )
        let state = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: projection,
            gitExcludeMode: .planned,
            additionalBindings: [intent],
            additionalProjects: [proposedProject],
            projectPolicyOverrides: [
                proposedProject.id: proposedProject.manageGitExclude,
            ]
        )
        return ProjectBindingConfirmationPreview(
            intent: intent,
            changeSet: state.changeSet,
            proposedProject: proposedProject
        )
    }

    @MainActor
    static func currentBindingChangeSet(
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        intentProjection: ProjectBindingIntentProjection = .current
    ) throws -> ProjectBindingChangeSet {
        try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: intentProjection,
            gitExcludeMode: .planned
        ).changeSet
    }

    @MainActor
    static func collectionMemberChangePreview(
        collectionID: UUID,
        desiredMemberSkillIDs: [String],
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> ProjectCollectionMemberChangePreview {
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        guard let collection = collections.first(where: { $0.id == collectionID }) else {
            throw ProjectBindingExecutionError.collectionNotFound(collectionID)
        }
        let desiredMembers = uniqueStrings(desiredMemberSkillIDs)
        let allBindings = try modelContext.fetch(
            FetchDescriptor<ProjectCollectionBindingRecord>()
        ).map(ProjectBindingIntentSnapshot.init)
        let bindings = allBindings.filter { $0.collectionID == collectionID }
        let affectedProjectIDs = Array(Set(bindings.map(\.projectID))).sorted(by: uuidLess)
        let memberChange = ProjectCollectionMemberProjection(
            collectionID: collectionID,
            expectedMemberSkillIDs: collection.memberSkillIDs,
            desiredMemberSkillIDs: desiredMembers
        )
        let unscopedProjection = ProjectBindingIntentProjection(
            collectionMemberChanges: [memberChange],
            affectedProjectIDs: affectedProjectIDs
        )
        let currentState = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: .current
        )
        let projectedState = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: unscopedProjection
        )
        let changedSkillIDs = Set(collection.memberSkillIDs)
            .symmetricDifference(Set(desiredMembers))
        let candidateLedgerIDs = lifecycleCandidateLedgerIDs(
            bindings: bindings,
            collections: collections,
            ledgers: currentState.ledgerRecords,
            projectedGraph: projectedState.graph,
            restrictingSkillIDs: changedSkillIDs,
            remainingBindings: allBindings,
            projectedCollections: collections.map { current in
                current.id == collectionID
                    ? ProjectBindingCollectionSnapshot(
                        id: current.id,
                        memberSkillIDs: desiredMembers
                    )
                    : ProjectBindingCollectionSnapshot(current)
            }
        )
        let paths = lifecycleOperationPaths(
            currentGraph: currentState.graph,
            projectedGraph: projectedState.graph,
            currentConflicts: currentState.changeSet.conflicts,
            projectedConflicts: projectedState.changeSet.conflicts,
            affectedBindingIDs: Set(bindings.map(\.id)),
            affectedSkillIDs: changedSkillIDs,
            candidateLedgerIDs: Set(candidateLedgerIDs),
            ledgers: currentState.ledgerRecords
        )
        let executionProjection = ProjectBindingIntentProjection(
            collectionMemberChanges: [memberChange],
            operationLinkPaths: paths,
            affectedProjectIDs: affectedProjectIDs
        )
        let finalState = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: executionProjection,
            gitExcludeMode: .planned
        )
        return ProjectCollectionMemberChangePreview(
            collectionID: collectionID,
            expectedMemberSkillIDs: collection.memberSkillIDs,
            desiredMemberSkillIDs: desiredMembers,
            affectedBindings: bindings.sorted { $0.id.uuidString < $1.id.uuidString },
            affectedProjectIDs: affectedProjectIDs,
            executionProjection: executionProjection,
            changeSet: finalState.changeSet
        )
    }

    @MainActor
    static func confirmCollectionMemberChange(
        _ preview: ProjectCollectionMemberChangePreview,
        choice: ProjectCollectionMemberChangeChoice,
        modelContext: ModelContext,
        skills: @escaping () -> [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) throws -> ProjectCollectionMemberChangeResult {
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        guard let collection = collections.first(where: { $0.id == preview.collectionID }) else {
            throw ProjectBindingExecutionError.collectionNotFound(preview.collectionID)
        }
        guard collection.memberSkillIDs == preview.expectedMemberSkillIDs else {
            throw ProjectBindingExecutionError.collectionMembersChanged(preview.collectionID)
        }
        let currentBindings = try modelContext.fetch(
            FetchDescriptor<ProjectCollectionBindingRecord>()
        ).filter { $0.collectionID == preview.collectionID }
            .map(ProjectBindingIntentSnapshot.init)
            .sorted { $0.id.uuidString < $1.id.uuidString }
        guard currentBindings == preview.affectedBindings else {
            throw ProjectBindingExecutionError.bindingSetChanged
        }
        collection.memberSkillIDs = preview.desiredMemberSkillIDs
        do {
            try hooks.saveModelContext(modelContext, .collectionMembers(preview.collectionID))
        } catch {
            modelContext.rollback()
            throw error
        }
        guard choice == .apply else {
            return ProjectCollectionMemberChangeResult(saved: true, executionReport: nil)
        }
        let report = execute(
            preview.changeSet,
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: preview.executionProjection,
            hooks: hooks
        )
        return ProjectCollectionMemberChangeResult(saved: true, executionReport: report)
    }

    @MainActor
    static func bindingRemovalPreview(
        bindingIDs: [UUID],
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> ProjectBindingRemovalPreview {
        let requestedIDs = Set(bindingIDs)
        let bindingRecords = try modelContext.fetch(
            FetchDescriptor<ProjectCollectionBindingRecord>()
        )
        let bindings = bindingRecords.filter { requestedIDs.contains($0.id) }
            .map(ProjectBindingIntentSnapshot.init)
            .sorted { $0.id.uuidString < $1.id.uuidString }
        guard bindings.count == requestedIDs.count else {
            throw ProjectBindingExecutionError.bindingSetChanged
        }
        let projects = Array(Set(bindings.map(\.projectID))).sorted(by: uuidLess)
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        let currentState = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: .current
        )
        let unscopedProjection = ProjectBindingIntentProjection(
            excludedBindings: bindings,
            affectedProjectIDs: projects
        )
        let projectedState = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: unscopedProjection
        )
        let candidateLedgerIDs = lifecycleCandidateLedgerIDs(
            bindings: bindings,
            collections: collections,
            ledgers: currentState.ledgerRecords,
            projectedGraph: projectedState.graph,
            remainingBindings: bindingRecords.filter {
                !requestedIDs.contains($0.id)
            }.map(ProjectBindingIntentSnapshot.init),
            projectedCollections: collections.map(ProjectBindingCollectionSnapshot.init)
        )
        let paths = lifecycleOperationPaths(
            currentGraph: currentState.graph,
            projectedGraph: projectedState.graph,
            currentConflicts: currentState.changeSet.conflicts,
            projectedConflicts: projectedState.changeSet.conflicts,
            affectedBindingIDs: Set(bindings.map(\.id)),
            affectedSkillIDs: [],
            candidateLedgerIDs: Set(candidateLedgerIDs),
            ledgers: currentState.ledgerRecords
        )
        let executionProjection = ProjectBindingIntentProjection(
            excludedBindings: bindings,
            operationLinkPaths: paths,
            affectedProjectIDs: projects
        )
        let finalState = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: executionProjection,
            gitExcludeMode: .planned
        )
        let lifecycleLedgerIDs = Array(Set(
            candidateLedgerIDs + finalState.changeSet.linksToRetarget.map(\.ledgerID)
        )).sorted(by: uuidLess)
        return ProjectBindingRemovalPreview(
            bindings: bindings,
            affectedProjectIDs: projects,
            candidateLedgerIDs: lifecycleLedgerIDs,
            executionProjection: executionProjection,
            changeSet: finalState.changeSet
        )
    }

    @MainActor
    static func collectionDeletionPreview(
        collectionID: UUID,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        importedPaths: [String: String] = AgentRegistry.storedImportedAgentFolders(),
        fileManager: FileManager = .default
    ) throws -> ProjectCollectionDeletionPreview {
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        guard let collection = collections.first(where: { $0.id == collectionID }) else {
            throw ProjectBindingExecutionError.collectionNotFound(collectionID)
        }
        let bindingIDs = try modelContext.fetch(
            FetchDescriptor<ProjectCollectionBindingRecord>()
        ).filter { $0.collectionID == collectionID }.map(\.id)
        let removal = try bindingRemovalPreview(
            bindingIDs: bindingIDs,
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager
        )
        var previouslyRemovedAgentIDs = Set<String>()
        var globalMountReaderImpacts: [GlobalMountReaderImpactPreview] = []
        let nativeEdges = NativeCollectionService.nativeEdges(modelContext: modelContext)
        // A native edge has no global links to remove; its config entry is a native disable.
        for agentID in collection.mountedAgentIDs.sorted()
        where !nativeEdges.contains(CollectionMountIntentEdge(collectionID: collection.id, agentID: agentID)) {
            globalMountReaderImpacts.append(try globalMountReaderImpactPreview(
                collectionID: collection.id,
                agentID: agentID,
                desiredMounted: false,
                modelContext: modelContext,
                skills: skills,
                compatibility: compatibility,
                canonicalLibraryURL: canonicalLibraryURL,
                homeURL: homeURL,
                importedPaths: importedPaths,
                previouslyRemovedAgentIDs: previouslyRemovedAgentIDs,
                fileManager: fileManager
            ))
            previouslyRemovedAgentIDs.insert(agentID)
        }
        return ProjectCollectionDeletionPreview(
            collectionID: collection.id,
            expectedName: collection.name,
            expectedMemberSkillIDs: collection.memberSkillIDs,
            expectedMountedAgentIDs: collection.mountedAgentIDs,
            globalMountReaderImpacts: globalMountReaderImpacts,
            removal: removal
        )
    }

    @MainActor
    static func confirmBindingRemoval(
        _ preview: ProjectBindingRemovalPreview,
        modelContext: ModelContext,
        skills: @escaping () -> [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) throws -> ProjectBindingLifecycleResult {
        try requireExactBindingIntents(preview.bindings, modelContext: modelContext)
        let report = execute(
            preview.changeSet,
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: preview.executionProjection,
            hooks: hooks
        )
        guard lifecycleCleanupCompleted(report) else {
            return ProjectBindingLifecycleResult(
                finalization: .blocked,
                executionReport: report
            )
        }
        try deleteExactBindingIntents(
            preview.bindings,
            modelContext: modelContext,
            hooks: hooks,
            save: false
        )
        _ = try pruneEmptyProjects(
            projectIDs: Set(preview.affectedProjectIDs),
            excludingBindingIDs: Set(preview.bindings.map(\.id)),
            excludingLedgerIDs: [],
            modelContext: modelContext
        )
        do {
            try hooks.saveModelContext(
                modelContext,
                .removeBindingIntents(preview.bindings.map(\.id))
            )
        } catch {
            modelContext.rollback()
            throw error
        }
        return ProjectBindingLifecycleResult(
            finalization: .finalized,
            executionReport: report
        )
    }

    @MainActor
    static func confirmCollectionDeletion(
        _ preview: ProjectCollectionDeletionPreview,
        modelContext: ModelContext,
        skills: @escaping () -> [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) throws -> ProjectBindingLifecycleResult {
        let collectionsBeforeCleanup = try modelContext.fetch(
            FetchDescriptor<CollectionRecord>()
        )
        guard let collectionBeforeCleanup = collectionsBeforeCleanup.first(where: {
            $0.id == preview.collectionID
        }),
        collectionBeforeCleanup.name == preview.expectedName,
        collectionBeforeCleanup.memberSkillIDs == preview.expectedMemberSkillIDs,
        collectionBeforeCleanup.mountedAgentIDs == preview.expectedMountedAgentIDs
        else {
            throw ProjectBindingExecutionError.collectionChanged(preview.collectionID)
        }
        try requireExactBindingIntents(
            preview.removal.bindings,
            modelContext: modelContext
        )
        try requireExactCollectionBindingSet(
            collectionID: preview.collectionID,
            snapshots: preview.removal.bindings,
            modelContext: modelContext
        )
        let report = execute(
            preview.removal.changeSet,
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: preview.removal.executionProjection,
            hooks: hooks
        )
        guard lifecycleCleanupCompleted(report) else {
            return ProjectBindingLifecycleResult(
                finalization: .blocked,
                executionReport: report
            )
        }
        try requireExactCollectionBindingSet(
            collectionID: preview.collectionID,
            snapshots: preview.removal.bindings,
            modelContext: modelContext
        )
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        guard let collection = collections.first(where: { $0.id == preview.collectionID }) else {
            throw ProjectBindingExecutionError.collectionNotFound(preview.collectionID)
        }
        guard collection.name == preview.expectedName,
              collection.memberSkillIDs == preview.expectedMemberSkillIDs,
              collection.mountedAgentIDs == preview.expectedMountedAgentIDs
        else {
            throw ProjectBindingExecutionError.collectionChanged(preview.collectionID)
        }
        try deleteExactBindingIntents(
            preview.removal.bindings,
            modelContext: modelContext,
            hooks: hooks,
            save: false
        )
        modelContext.delete(collection)
        _ = try pruneEmptyProjects(
            projectIDs: Set(preview.removal.affectedProjectIDs),
            excludingBindingIDs: Set(preview.removal.bindings.map(\.id)),
            excludingLedgerIDs: [],
            modelContext: modelContext
        )
        do {
            try hooks.saveModelContext(modelContext, .deleteCollection(preview.collectionID))
        } catch {
            modelContext.rollback()
            throw error
        }
        return ProjectBindingLifecycleResult(
            finalization: .finalized,
            executionReport: report
        )
    }

    @MainActor
    static func forceForgetBindings(
        _ preview: ProjectBindingRemovalPreview,
        deletingCollection collectionPreview: ProjectCollectionDeletionPreview? = nil,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) throws {
        let fresh = try bindingRemovalPreview(
            bindingIDs: preview.bindings.map(\.id),
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager
        )
        guard fresh.bindings == preview.bindings,
              fresh.candidateLedgerIDs == preview.candidateLedgerIDs
        else {
            throw ProjectBindingExecutionError.bindingSetChanged
        }
        var collectionToDelete: CollectionRecord?
        if let collectionPreview {
            guard collectionPreview.removal.bindings == preview.bindings else {
                throw ProjectBindingExecutionError.bindingSetChanged
            }
            let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
            guard let collection = collections.first(where: {
                $0.id == collectionPreview.collectionID
            }),
            collection.name == collectionPreview.expectedName,
            collection.memberSkillIDs == collectionPreview.expectedMemberSkillIDs,
            collection.mountedAgentIDs == collectionPreview.expectedMountedAgentIDs
            else {
                throw ProjectBindingExecutionError.collectionChanged(
                    collectionPreview.collectionID
                )
            }
            try requireExactCollectionBindingSet(
                collectionID: collectionPreview.collectionID,
                snapshots: collectionPreview.removal.bindings,
                modelContext: modelContext
            )
            collectionToDelete = collection
        }
        do {
            let ledgers = try modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
            let candidateIDs = Set(fresh.candidateLedgerIDs)
            for ledger in ledgers where candidateIDs.contains(ledger.id) {
                ledger.cleanupState = ManagedProjectLinkCleanupState.unresolved.rawValue
            }
            try deleteExactBindingIntents(
                fresh.bindings,
                modelContext: modelContext,
                hooks: hooks,
                save: false
            )
            try forgetConfigEntries(of: fresh.bindings, modelContext: modelContext)
            if let collectionToDelete {
                modelContext.delete(collectionToDelete)
            }
            _ = try pruneEmptyProjects(
                projectIDs: Set(fresh.affectedProjectIDs),
                excludingBindingIDs: Set(fresh.bindings.map(\.id)),
                excludingLedgerIDs: [],
                modelContext: modelContext
            )
            try hooks.saveModelContext(
                modelContext,
                .forceForget(fresh.bindings.map(\.id))
            )
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    @MainActor
    static func librarySkillDeletionPreview(
        skill: Skill,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> ProjectLibrarySkillDeletionPreview {
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        let affectedCollections = collections.filter { collection in
            collection.memberSkillIDs.contains {
                CollectionSupport.memberID($0, matches: skill, skills: skills)
            }
        }
        let affectedCollectionIDs = Set(affectedCollections.map(\.id))
        let expectedMembers = Dictionary(uniqueKeysWithValues: affectedCollections.map {
            ($0.id, $0.memberSkillIDs)
        })
        let desiredMembers = Dictionary(uniqueKeysWithValues: affectedCollections.map {
            collection in
            (
                collection.id,
                collection.memberSkillIDs.filter {
                    !CollectionSupport.memberID($0, matches: skill, skills: skills)
                }
            )
        })
        let changes = affectedCollections.map { collection in
            ProjectCollectionMemberProjection(
                collectionID: collection.id,
                expectedMemberSkillIDs: collection.memberSkillIDs,
                desiredMemberSkillIDs: desiredMembers[collection.id] ?? []
            )
        }
        let allBindings = try modelContext.fetch(
            FetchDescriptor<ProjectCollectionBindingRecord>()
        ).map(ProjectBindingIntentSnapshot.init)
        let bindings = allBindings.filter {
            affectedCollectionIDs.contains($0.collectionID)
        }
        let affectedSkillIDs = Set([skill.persistenceID, skill.id])
        let currentState = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: .current
        )
        let affectedLedgers = currentState.ledgerRecords.filter {
            affectedSkillIDs.contains($0.skillID)
        }
        let projects = Array(Set(
            bindings.map(\.projectID) + affectedLedgers.map(\.projectID)
        )).sorted(by: uuidLess)
        let unscopedProjection = ProjectBindingIntentProjection(
            collectionMemberChanges: changes,
            affectedProjectIDs: projects
        )
        let projectedState = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: unscopedProjection
        )
        let candidateLedgerIDs = lifecycleCandidateLedgerIDs(
            bindings: bindings,
            collections: affectedCollections,
            ledgers: currentState.ledgerRecords,
            projectedGraph: projectedState.graph,
            restrictingSkillIDs: affectedSkillIDs,
            remainingBindings: allBindings,
            projectedCollections: collections.map { current in
                ProjectBindingCollectionSnapshot(
                    id: current.id,
                    memberSkillIDs: desiredMembers[current.id] ?? current.memberSkillIDs
                )
            }
        )
        let paths = lifecycleOperationPaths(
            currentGraph: currentState.graph,
            projectedGraph: projectedState.graph,
            currentConflicts: currentState.changeSet.conflicts,
            projectedConflicts: projectedState.changeSet.conflicts,
            affectedBindingIDs: Set(bindings.map(\.id)),
            affectedSkillIDs: affectedSkillIDs,
            candidateLedgerIDs: Set(candidateLedgerIDs),
            ledgers: currentState.ledgerRecords
        )
        let executionProjection = ProjectBindingIntentProjection(
            collectionMemberChanges: changes,
            operationLinkPaths: paths,
            affectedProjectIDs: projects
        )
        let finalState = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: executionProjection,
            gitExcludeMode: .planned
        )
        let lifecycleLedgerIDs = Array(Set(
            candidateLedgerIDs + finalState.changeSet.linksToRetarget.map(\.ledgerID)
        )).sorted(by: uuidLess)
        return ProjectLibrarySkillDeletionPreview(
            skillID: skill.persistenceID,
            legacySkillID: skill.id,
            affectedCollectionIDs: affectedCollectionIDs.sorted(by: uuidLess),
            affectedProjectIDs: projects,
            affectedBindings: bindings.sorted { $0.id.uuidString < $1.id.uuidString },
            expectedMembersByCollection: expectedMembers,
            desiredMembersByCollection: desiredMembers,
            executionProjection: executionProjection,
            candidateLedgerIDs: lifecycleLedgerIDs,
            candidateLedgers: currentState.ledgerRecords.filter {
                lifecycleLedgerIDs.contains($0.id)
            }.map(ManagedProjectLinkSnapshot.init).sorted {
                $0.id.uuidString < $1.id.uuidString
            },
            affectedLedgers: affectedLedgers.map(ManagedProjectLinkSnapshot.init).sorted {
                $0.id.uuidString < $1.id.uuidString
            },
            changeSet: finalState.changeSet
        )
    }

    @MainActor
    static func confirmLibrarySkillProjectCleanup(
        _ preview: ProjectLibrarySkillDeletionPreview,
        modelContext: ModelContext,
        skills: @escaping () -> [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) throws -> ProjectBindingLifecycleResult {
        try requireCurrentLibrarySkillPreview(preview, modelContext: modelContext)
        let report = execute(
            preview.changeSet,
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: preview.executionProjection,
            hooks: hooks
        )
        return ProjectBindingLifecycleResult(
            finalization: lifecycleCleanupCompleted(report) ? .finalized : .blocked,
            executionReport: report
        )
    }

    @MainActor
    @discardableResult
    static func commitLibrarySkillDeletionMembership(
        _ preview: ProjectLibrarySkillDeletionPreview,
        leavingUnresolvedLinks: Bool,
        modelContext: ModelContext,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) throws -> [UUID] {
        try requireCurrentLibrarySkillPreview(
            preview,
            modelContext: modelContext,
            allowingCleanupProgress: true
        )
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        let affectedCollections = try preview.affectedCollectionIDs.map { collectionID in
            guard let collection = collections.first(where: { $0.id == collectionID }) else {
                throw ProjectBindingExecutionError.collectionNotFound(collectionID)
            }
            return collection
        }
        let ledgers = leavingUnresolvedLinks
            ? try modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
            : []
        var changedLedgerIDs: [UUID] = []
        do {
            for collection in affectedCollections {
                collection.memberSkillIDs = preview.desiredMembersByCollection[collection.id] ?? []
            }
            let candidateIDs = Set(preview.candidateLedgerIDs)
            let candidateSnapshots = firstValues(
                preview.candidateLedgers,
                identifiedBy: \.id
            )
            for ledger in ledgers where candidateIDs.contains(ledger.id) {
                guard let snapshot = candidateSnapshots[ledger.id],
                      ledger.projectID == snapshot.projectID,
                      ledger.destinationID == snapshot.destinationID,
                      ledger.skillID == snapshot.skillID,
                      standardizedPath(ledger.linkPath)
                        == standardizedPath(snapshot.linkPath),
                      ledger.lastWrittenTargetPath == snapshot.lastWrittenTargetPath
                else { continue }
                if ledger.typedCleanupState == .active {
                    ledger.cleanupState = ManagedProjectLinkCleanupState.unresolved.rawValue
                    changedLedgerIDs.append(ledger.id)
                }
            }
            try hooks.saveModelContext(
                modelContext,
                .librarySkillMembership(preview.skillID)
            )
        } catch {
            modelContext.rollback()
            throw error
        }
        return changedLedgerIDs.sorted(by: uuidLess)
    }

    @MainActor
    static func restoreLibrarySkillDeletionMembership(
        _ preview: ProjectLibrarySkillDeletionPreview,
        restoringLedgerIDs: [UUID] = [],
        modelContext: ModelContext,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) throws {
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        let affectedCollections = try preview.affectedCollectionIDs.map { collectionID in
            guard let collection = collections.first(where: { $0.id == collectionID }),
                  collection.memberSkillIDs
                    == preview.desiredMembersByCollection[collectionID]
            else {
                throw ProjectBindingExecutionError.collectionMembersChanged(collectionID)
            }
            return collection
        }
        let ledgers = try modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
        let restoringIDs = Set(restoringLedgerIDs)
        let restorableSnapshots = preview.candidateLedgers.filter {
            restoringIDs.contains($0.id)
                && $0.cleanupState == ManagedProjectLinkCleanupState.active.rawValue
        }
        guard Set(restorableSnapshots.map(\.id)) == restoringIDs else {
            throw ProjectBindingExecutionError.debtSetChanged
        }
        let ledgerRestorations = try restorableSnapshots.map { snapshot in
            guard let ledger = ledgers.first(where: { $0.id == snapshot.id }) else {
                throw ProjectBindingExecutionError.debtSetChanged
            }
            guard ledger.projectID == snapshot.projectID,
                  ledger.destinationID == snapshot.destinationID,
                  ledger.skillID == snapshot.skillID,
                  standardizedPath(ledger.linkPath) == standardizedPath(snapshot.linkPath),
                  ledger.lastWrittenTargetPath == snapshot.lastWrittenTargetPath,
                  ledger.typedCleanupState == .unresolved
            else {
                throw ProjectBindingExecutionError.debtSetChanged
            }
            return ledger
        }
        do {
            for collection in affectedCollections {
                collection.memberSkillIDs = preview.expectedMembersByCollection[collection.id] ?? []
            }
            for ledger in ledgerRestorations {
                ledger.cleanupState = ManagedProjectLinkCleanupState.active.rawValue
            }
            try hooks.saveModelContext(
                modelContext,
                .librarySkillMembership(preview.skillID)
            )
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    @MainActor
    static func reapplyAllPreview(
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> ProjectBindingBatchPreview {
        let projection = ProjectBindingIntentProjection(
            operationSelection: .reapplyOnly
        )
        let changeSet = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: projection,
            gitExcludeMode: .planned
        ).changeSet
        return ProjectBindingBatchPreview(
            executionProjection: projection,
            changeSet: changeSet
        )
    }

    @MainActor
    static func reapplyProjectPreview(
        projectID: UUID,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> ProjectBindingBatchPreview {
        let projects = try modelContext.fetch(FetchDescriptor<BoundProjectRecord>())
        guard projects.contains(where: { $0.id == projectID }) else {
            throw ProjectBindingExecutionError.projectNotFound(projectID)
        }
        let projection = ProjectBindingIntentProjection(
            affectedProjectIDs: [projectID],
            operationSelection: .reapplyOnly
        )
        let changeSet = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: projection,
            gitExcludeMode: .planned
        ).changeSet
        return ProjectBindingBatchPreview(
            executionProjection: projection,
            changeSet: changeSet
        )
    }

    @MainActor
    static func cleanStaleLinksPreview(
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> ProjectBindingBatchPreview {
        let state = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: .current
        )
        let removalPaths = state.changeSet.linksToRemove.map(\.linkPath)
        let projectIDs = Array(Set(state.changeSet.linksToRemove.map(\.projectID)))
            .sorted(by: uuidLess)
        let projection = ProjectBindingIntentProjection(
            operationLinkPaths: removalPaths,
            affectedProjectIDs: projectIDs,
            operationSelection: .removalsOnly
        )
        let preview = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: projection,
            gitExcludeMode: .planned
        ).changeSet
        return ProjectBindingBatchPreview(
            executionProjection: projection,
            changeSet: preview
        )
    }

    @MainActor
    static func executeBatchLifecycle(
        _ preview: ProjectBindingBatchPreview,
        modelContext: ModelContext,
        skills: @escaping () -> [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) throws -> ProjectBindingLifecycleResult {
        let report = execute(
            preview.changeSet,
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: preview.executionProjection,
            hooks: hooks
        )
        let completed = lifecycleCleanupCompleted(report)
        if completed {
            let projectIDs = Set(
                preview.changeSet.linksToRemove.map(\.projectID)
                    + preview.changeSet.linksToCreate.map(\.key.projectID)
                    + preview.changeSet.linksToRetarget.map(\.key.projectID)
            )
            let removed = try pruneEmptyProjects(
                projectIDs: projectIDs,
                excludingBindingIDs: [],
                excludingLedgerIDs: [],
                modelContext: modelContext
            )
            if !removed.isEmpty {
                do {
                    try hooks.saveModelContext(modelContext, .pruneProjects(removed))
                } catch {
                    modelContext.rollback()
                    throw error
                }
            }
        }
        return ProjectBindingLifecycleResult(
            finalization: completed ? .finalized : .blocked,
            executionReport: report
        )
    }

    @MainActor
    static func unresolvedDebtPreview(
        ledgerIDs: [UUID],
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> ProjectBindingDebtPreview {
        let requestedIDs = Set(ledgerIDs)
        let records = try modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
        let ledgers = records.filter {
            requestedIDs.contains($0.id)
                && $0.typedCleanupState == .unresolved
        }.map(ManagedProjectLinkSnapshot.init).sorted {
            $0.id.uuidString < $1.id.uuidString
        }
        guard ledgers.count == requestedIDs.count else {
            throw ProjectBindingExecutionError.debtSetChanged
        }
        let stateChanges = ledgers.map { ledger in
            ProjectManagedLinkStateProjection(
                ledgerID: ledger.id,
                expectedCleanupState: ManagedProjectLinkCleanupState.unresolved.rawValue,
                desiredCleanupState: ManagedProjectLinkCleanupState.active.rawValue
            )
        }
        let projection = ProjectBindingIntentProjection(
            managedLinkStateChanges: stateChanges,
            operationLinkPaths: ledgers.map(\.linkPath),
            affectedProjectIDs: Array(Set(ledgers.map(\.projectID)))
        )
        let state = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: projection,
            gitExcludeMode: .planned
        )
        return ProjectBindingDebtPreview(
            ledgers: ledgers,
            executionProjection: projection,
            changeSet: state.changeSet
        )
    }

    @MainActor
    static func retryUnresolvedDebt(
        _ preview: ProjectBindingDebtPreview,
        modelContext: ModelContext,
        skills: @escaping () -> [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) throws -> ProjectBindingLifecycleResult {
        let records = try modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
        for snapshot in preview.ledgers {
            guard let record = records.first(where: { $0.id == snapshot.id }),
                  ManagedProjectLinkSnapshot(record) == snapshot,
                  record.typedCleanupState == .unresolved
            else {
                throw ProjectBindingExecutionError.debtSetChanged
            }
        }
        let report = execute(
            preview.changeSet,
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: preview.executionProjection,
            hooks: hooks
        )
        guard lifecycleCleanupCompleted(report) else {
            return ProjectBindingLifecycleResult(
                finalization: .blocked,
                executionReport: report
            )
        }
        let remainingRecords = try modelContext.fetch(
            FetchDescriptor<ManagedProjectLinkRecord>()
        )
        let selectedIDs = Set(preview.ledgers.map(\.id))
        let resolvedRecords = remainingRecords.filter {
            selectedIDs.contains($0.id) && $0.typedCleanupState == .unresolved
        }
        for record in resolvedRecords {
            record.cleanupState = ManagedProjectLinkCleanupState.active.rawValue
        }
        if !resolvedRecords.isEmpty {
            do {
                try hooks.saveModelContext(
                    modelContext,
                    .retryDebt(preview.ledgers.map(\.id))
                )
            } catch {
                modelContext.rollback()
                throw error
            }
        }
        let removedProjects = try pruneEmptyProjects(
            projectIDs: Set(preview.ledgers.map(\.projectID)),
            excludingBindingIDs: [],
            excludingLedgerIDs: [],
            modelContext: modelContext
        )
        if !removedProjects.isEmpty {
            do {
                try hooks.saveModelContext(
                    modelContext,
                    .pruneProjects(removedProjects)
                )
            } catch {
                modelContext.rollback()
                throw error
            }
        }
        return ProjectBindingLifecycleResult(
            finalization: .finalized,
            executionReport: report
        )
    }

    @MainActor
    static func dismissUnresolvedDebt(
        _ preview: ProjectBindingDebtPreview,
        modelContext: ModelContext,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) throws {
        let records = try modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
        let selectedRecords = try preview.ledgers.map { snapshot in
            guard let record = records.first(where: { $0.id == snapshot.id }),
                  ManagedProjectLinkSnapshot(record) == snapshot,
                  record.typedCleanupState == .unresolved
            else {
                throw ProjectBindingExecutionError.debtSetChanged
            }
            return record
        }
        do {
            for record in selectedRecords {
                modelContext.delete(record)
            }
            _ = try pruneEmptyProjects(
                projectIDs: Set(preview.ledgers.map(\.projectID)),
                excludingBindingIDs: [],
                excludingLedgerIDs: Set(preview.ledgers.map(\.id)),
                modelContext: modelContext
            )
            try hooks.saveModelContext(
                modelContext,
                .dismissDebt(preview.ledgers.map(\.id))
            )
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    @MainActor
    static func gitExcludePolicyPreview(
        projectID: UUID,
        enabled: Bool,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> ProjectGitExcludePolicyPreview {
        let projects = try modelContext.fetch(FetchDescriptor<BoundProjectRecord>())
        guard let project = projects.first(where: { $0.id == projectID }) else {
            throw ProjectBindingExecutionError.projectNotFound(projectID)
        }
        let allBindings = try modelContext.fetch(
            FetchDescriptor<ProjectCollectionBindingRecord>()
        )
        let state = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: .current,
            gitExcludeMode: .actual
        )
        let validation = state.projectValidations[projectID] ?? .failure(.projectUnavailable)
        let currentProbe = state.changeSet.gitExcludeProbes.first(where: {
            $0.projectID == projectID
        }) ?? GitExcludeProbe(
            projectID: projectID,
            state: .gitUnavailable(String(localized: "Project Git exclude state is unavailable.")),
            currentEntries: [],
            desiredEntries: [],
            edit: nil
        )
        let affectedProjects: [BoundProjectRecord]
        if !enabled,
           case let .success(selectedSnapshot) = validation,
           let selectedTopology = selectedSnapshot.gitTopology {
            let commonDirectoryPath = URL(
                fileURLWithPath: selectedTopology.commonDirectoryPath
            ).standardizedFileURL.path
            let registeredWorktreePaths = Set(
                selectedTopology.registeredWorktreePaths.map(standardizedPath)
            )
            affectedProjects = projects.filter { candidate in
                if case let .success(snapshot) = state.projectValidations[candidate.id] {
                    guard let topology = snapshot.gitTopology else { return false }
                    return URL(fileURLWithPath: topology.commonDirectoryPath)
                        .standardizedFileURL.path == commonDirectoryPath
                }
                let locatorPath = standardizedPath(candidate.path)
                let resolvedLocatorPath = URL(fileURLWithPath: candidate.path)
                    .resolvingSymlinksInPath().standardizedFileURL.path
                return registeredWorktreePaths.contains(locatorPath)
                    || registeredWorktreePaths.contains(resolvedLocatorPath)
            }
        } else {
            affectedProjects = [project]
        }
        let affectedProjectIDs = affectedProjects.map(\.id).sorted(by: uuidLess)
        let affectedProjectIDSet = Set(affectedProjectIDs)
        let affectedBindings = allBindings.filter {
            affectedProjectIDSet.contains($0.projectID)
        }
        let affectedBindingIDs = affectedBindings.map(\.id).sorted(by: uuidLess)
        let expectedPolicies = Dictionary(uniqueKeysWithValues: affectedProjects.map {
            ($0.id, $0.manageGitExclude)
        })
        let affectedWorktreePaths: [String]
        if case let .success(snapshot) = validation,
           let topology = snapshot.gitTopology {
            affectedWorktreePaths = topology.registeredWorktreePaths.sorted()
        } else {
            affectedWorktreePaths = []
        }
        let probe: GitExcludeProbe
        if enabled {
            probe = GitExcludeService.probe(
                projectID: projectID,
                manageGitExclude: true,
                projectValidation: validation,
                desiredEntries: currentProbe.desiredEntries,
                affectedProjectIDs: affectedProjectIDs,
                affectedBindingIDs: affectedBindingIDs,
                fileManager: fileManager
            )
        } else {
            probe = GitExcludeService.repositoryWideRemovalProbe(
                projectID: projectID,
                projectValidation: validation,
                affectedProjectIDs: affectedProjectIDs,
                affectedBindingIDs: affectedBindingIDs,
                fileManager: fileManager
            )
        }
        return ProjectGitExcludePolicyPreview(
            change: ProjectGitExcludePolicyChange(
                projectID: projectID,
                expectedEnabled: project.manageGitExclude,
                desiredEnabled: enabled,
                affectedBindingIDs: affectedBindingIDs,
                affectedProjectIDs: affectedProjectIDs,
                affectedWorktreePaths: affectedWorktreePaths,
                expectedPoliciesByProject: expectedPolicies
            ),
            probe: probe
        )
    }

    @MainActor
    static func confirmGitExcludePolicyChange(
        _ preview: ProjectGitExcludePolicyPreview,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) -> GitExcludeExecutionResult {
        do {
            if let edit = preview.probe.edit {
                hooks.beforeGitExcludeRevalidation(edit)
            }
            let fresh = try gitExcludePolicyPreview(
                projectID: preview.change.projectID,
                enabled: preview.change.desiredEnabled,
                modelContext: modelContext,
                skills: skills,
                compatibility: compatibility,
                canonicalLibraryURL: canonicalLibraryURL,
                homeURL: homeURL,
                fileManager: fileManager
            )
            guard fresh.change == preview.change else {
                return .skipped(.needsApply)
            }

            let repositoryResult: GitExcludeExecutionResult
            if fresh.probe.state == .inSync
                || fresh.probe.state == .off
                || (!fresh.change.desiredEnabled && fresh.probe.state == .notGitRepository) {
                repositoryResult = .applied
            } else if let freshEdit = fresh.probe.edit,
                      let previewEdit = preview.probe.edit,
                      gitExcludeEdit(freshEdit, isAuthorizedBy: previewEdit) {
                let projects = try modelContext.fetch(FetchDescriptor<BoundProjectRecord>())
                let validations = Dictionary(uniqueKeysWithValues: projects.map { project in
                    (
                        project.id,
                        BoundProjectSupport.validate(project, otherProjects: projects)
                    )
                })
                repositoryResult = GitExcludeService.execute(
                    freshEdit,
                    projectValidation: validations[freshEdit.projectID]
                        ?? .failure(.projectUnavailable),
                    fileManager: fileManager,
                    hooks: hooks.gitExcludeHooks
                )
            } else {
                repositoryResult = .skipped(fresh.probe.state)
            }
            guard repositoryResult == .applied else { return repositoryResult }

            let projects = try modelContext.fetch(FetchDescriptor<BoundProjectRecord>())
            let affectedProjects = projects.filter {
                preview.change.affectedProjectIDs.contains($0.id)
            }
            guard affectedProjects.count == preview.change.affectedProjectIDs.count,
                  affectedProjects.allSatisfy({ project in
                      preview.change.expectedPoliciesByProject[project.id]
                          == project.manageGitExclude
                  }) else {
                return .skipped(.needsApply)
            }
            for project in affectedProjects {
                project.manageGitExclude = preview.change.desiredEnabled
            }
            do {
                try hooks.saveModelContext(
                    modelContext,
                    .projectGitExcludePolicy(preview.change.projectID)
                )
                return .applied
            } catch {
                modelContext.rollback()
                return .failed(error.localizedDescription)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    @MainActor
    private static func currentExecutionState(
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL,
        homeURL: URL,
        fileManager: FileManager,
        intentProjection: ProjectBindingIntentProjection,
        gitExcludeMode: ProjectGitExcludeDesiredMode = .none,
        additionalBindings: [ProjectBindingIntentSnapshot] = [],
        additionalProjects: [ProposedBoundProject] = [],
        projectPolicyOverrides: [UUID: Bool] = [:]
    ) throws -> ProjectBindingCurrentExecutionState {
        let storedProjectRecords = try modelContext.fetch(FetchDescriptor<BoundProjectRecord>())
        let storedProjectIDs = Set(storedProjectRecords.map(\.id))
        let projectRecords = storedProjectRecords + additionalProjects.compactMap { project in
            storedProjectIDs.contains(project.id) ? nil : project.makeRecord()
        }
        let bindingRecords = try modelContext.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
        let collectionRecords = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        let ledgerRecords = try modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
        var projectValidations: [UUID: Result<BoundProjectSnapshot, BoundProjectIssue>] = [:]
        for project in projectRecords {
            projectValidations[project.id] = BoundProjectSupport.validate(
                project,
                otherProjects: projectRecords
            )
        }

        let currentBindings = bindingRecords.map(ProjectBindingIntentSnapshot.init)
        let currentBindingsByID = firstValues(currentBindings, identifiedBy: \.id)
        let excludedBindingIDs = Set(intentProjection.excludedBindings.compactMap { excluded -> UUID? in
            guard let current = currentBindingsByID[excluded.id] else {
                return excluded.id
            }
            return current == excluded ? excluded.id : nil
        })
        let projectedBindings = currentBindings.filter {
            !excludedBindingIDs.contains($0.id)
        } + additionalBindings.filter { proposed in
            !currentBindingsByID.keys.contains(proposed.id)
        }

        let currentCollections = collectionRecords.map(ProjectBindingCollectionSnapshot.init)
        let collectionChangesByID = firstValues(
            intentProjection.collectionMemberChanges,
            identifiedBy: \.collectionID
        )
        let projectedCollections = currentCollections.map { collection in
            guard let change = collectionChangesByID[collection.id],
                  collection.memberSkillIDs == change.expectedMemberSkillIDs
            else { return collection }
            return ProjectBindingCollectionSnapshot(
                id: collection.id,
                memberSkillIDs: change.desiredMemberSkillIDs
            )
        }

        let graph = buildExpectedGraph(ProjectBindingGraphInput(
            projects: projectRecords.map { record in
                let availability: ProjectBindingProjectAvailability
                switch projectValidations[record.id] {
                case let .success(snapshot):
                    availability = .available(snapshot)
                case let .failure(issue):
                    availability = .unavailable(issue)
                case nil:
                    availability = .unavailable(.projectUnavailable)
                }
                return ProjectBindingProjectSnapshot(
                    id: record.id,
                    locatorPath: record.path,
                    availability: availability
                )
            },
            bindings: projectedBindings,
            collections: projectedCollections,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL
        ))
        let managedLinkChangesByID = firstValues(
            intentProjection.managedLinkStateChanges,
            identifiedBy: \.ledgerID
        )
        let managedLinks = ledgerRecords.map { record in
            let current = ManagedProjectLinkSnapshot(record)
            guard let change = managedLinkChangesByID[current.id],
                  current.cleanupState == change.expectedCleanupState
            else { return current }
            return ManagedProjectLinkSnapshot(
                id: current.id,
                projectID: current.projectID,
                destinationID: current.destinationID,
                skillID: current.skillID,
                linkPath: current.linkPath,
                lastWrittenTargetPath: current.lastWrittenTargetPath,
                cleanupState: change.desiredCleanupState
            )
        }
        let disk = ProjectBindingDiskSnapshot.capture(
            graph: graph,
            managedLinks: managedLinks,
            fileManager: fileManager
        )
        let readerOutcomes = try assessReaderOutcomes(
            graph: graph,
            compatibility: compatibility,
            homeURL: homeURL
        )
        let unscopedChangeSet = plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: disk,
            managedLinks: managedLinks,
            readerOutcomes: readerOutcomes
        ))
        var baseChangeSet = scopedChangeSet(
            unscopedChangeSet,
            projection: intentProjection
        )
        (baseChangeSet.configOperations, baseChangeSet.configNotices) = try scopedConfigOperations(
            projectRecords: projectRecords,
            projectValidations: projectValidations,
            bindings: projectedBindings,
            collections: collectionRecords,
            skills: skills,
            projection: intentProjection,
            includeTracked: gitExcludeMode == .planned,
            modelContext: modelContext
        )
        let changeSet: ProjectBindingChangeSet
        switch gitExcludeMode {
        case .none:
            changeSet = baseChangeSet
        case .planned, .actual:
            let projectsForGitExclude = intentProjection.affectedProjectIDs.map { ids in
                let included = Set(ids)
                return projectRecords.filter { included.contains($0.id) }
            } ?? projectRecords
            let probes = gitExcludeProbes(
                projects: projectsForGitExclude,
                projectValidations: projectValidations,
                disk: disk,
                managedLinks: managedLinks,
                bindings: projectedBindings,
                changeSet: baseChangeSet,
                mode: gitExcludeMode,
                projectPolicyOverrides: projectPolicyOverrides,
                fileManager: fileManager
            )
            changeSet = ProjectBindingChangeSet(
                linksToCreate: baseChangeSet.linksToCreate,
                linksToRemove: baseChangeSet.linksToRemove,
                linksToRetarget: baseChangeSet.linksToRetarget,
                excludeEntriesToAdd: Array(Set(probes.flatMap { probe in
                    Set(probe.desiredEntries).subtracting(probe.currentEntries)
                })).sorted(),
                excludeEntriesToRemove: Array(Set(probes.flatMap { probe in
                    Set(probe.currentEntries).subtracting(probe.desiredEntries)
                })).sorted(),
                conflicts: baseChangeSet.conflicts,
                unavailableProjects: baseChangeSet.unavailableProjects,
                unresolvedOwnedLinks: baseChangeSet.unresolvedOwnedLinks,
                readerOutcomes: baseChangeSet.readerOutcomes,
                gitExcludeProbes: probes,
                configOperations: baseChangeSet.configOperations,
                configNotices: baseChangeSet.configNotices
            )
        }
        return ProjectBindingCurrentExecutionState(
            graph: graph,
            changeSet: changeSet,
            projectRecords: projectRecords,
            projectValidations: projectValidations,
            ledgerRecords: ledgerRecords,
            disk: disk
        )
    }

    @MainActor
    private static func scopedConfigOperations(
        projectRecords: [BoundProjectRecord],
        projectValidations: [UUID: Result<BoundProjectSnapshot, BoundProjectIssue>],
        bindings: [ProjectBindingIntentSnapshot],
        collections: [CollectionRecord],
        skills: [Skill],
        projection: ProjectBindingIntentProjection,
        includeTracked: Bool,
        modelContext: ModelContext
    ) throws -> ([ProjectNativeConfigOperation], [ProjectNativeConfigNotice]) {
        // A projection limited to named link paths (a lifecycle, a stale link, debt) touches
        // config only for the bindings it removes: their entries go with them.
        let removedTargets: Set<String>? = projection.operationLinkPaths == nil ? nil : Set(
            projection.excludedBindings.map { "\($0.projectID) \($0.collectionID)" }
        )
        if removedTargets?.isEmpty == true { return ([], []) }
        let ledger = try modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>()).compactMap(\.entry)
        let hasNative = bindings.contains { $0.destinationIDs.contains(where: NativeProjectDestination.isNative) }
        guard hasNative || ledger.contains(where: { $0.scope == "project" }) else { return ([], []) }
        let affected = projection.affectedProjectIDs.map(Set.init)
        var notices: [ProjectNativeConfigNotice] = []
        let operations = ProjectNativeConfigPlanner.plan(
            projects: projectRecords.map { record in
                let root: URL?
                if case let .success(snapshot) = projectValidations[record.id] {
                    root = URL(fileURLWithPath: snapshot.resolvedPath).standardizedFileURL
                } else {
                    root = nil
                }
                return .init(record: record, root: root)
            },
            bindings: bindings,
            collections: collections,
            skills: skills,
            ledger: ledger,
            includeTracked: includeTracked,
            notices: &notices
        )
        let scopedNotices = notices.filter { affected?.contains($0.projectID) ?? true }
        return (operations.filter { operation in
            guard affected?.contains(operation.projectID) ?? true else { return false }
            if let removedTargets, !removedTargets.contains("\(operation.projectID) \(operation.collectionID)") {
                return false
            }
            switch projection.operationSelection {
            case .all: return true
            case .removalsOnly: return operation.action == .disable
            case .reapplyOnly: return operation.action == .enable
            }
        }, scopedNotices)
    }

    private static func scopedChangeSet(
        _ changeSet: ProjectBindingChangeSet,
        projection: ProjectBindingIntentProjection
    ) -> ProjectBindingChangeSet {
        let allowedPaths = projection.operationLinkPaths.map(Set.init)
        let affectedProjects = projection.affectedProjectIDs.map(Set.init)
        func includes(projectID: UUID, path: String) -> Bool {
            (affectedProjects?.contains(projectID) ?? true)
                && (allowedPaths?.contains(standardizedPath(path)) ?? true)
        }

        let creates: [ProjectLinkCreate]
        let retargets: [ProjectLinkRetarget]
        switch projection.operationSelection {
        case .all, .reapplyOnly:
            creates = changeSet.linksToCreate.filter {
                includes(projectID: $0.key.projectID, path: $0.linkPath)
            }
            retargets = changeSet.linksToRetarget.filter {
                includes(projectID: $0.key.projectID, path: $0.linkPath)
            }
        case .removalsOnly:
            creates = []
            retargets = []
        }
        let removes = projection.operationSelection == .reapplyOnly
            ? []
            : changeSet.linksToRemove.filter {
                includes(projectID: $0.projectID, path: $0.linkPath)
            }
        let conflicts = changeSet.conflicts.filter { conflict in
            if let affectedProjects {
                guard let projectID = conflict.projectID,
                      affectedProjects.contains(projectID)
                else { return false }
            }
            guard let path = conflict.linkPath else { return true }
            return allowedPaths?.contains(standardizedPath(path)) ?? true
        }
        let unavailable = changeSet.unavailableProjects.filter {
            affectedProjects?.contains($0.projectID) ?? true
        }
        let unresolved = changeSet.unresolvedOwnedLinks.filter {
            includes(projectID: $0.projectID, path: $0.linkPath)
        }
        let readerOutcomes = changeSet.readerOutcomes.filter { outcome in
            let path = URL(fileURLWithPath: outcome.key.physicalDestinationPath)
                .appendingPathComponent(outcome.key.linkName).standardizedFileURL.path
            return includes(projectID: outcome.key.projectID, path: path)
        }
        return ProjectBindingChangeSet(
            linksToCreate: creates,
            linksToRemove: removes,
            linksToRetarget: retargets,
            excludeEntriesToAdd: [],
            excludeEntriesToRemove: [],
            conflicts: conflicts,
            unavailableProjects: unavailable,
            unresolvedOwnedLinks: unresolved,
            readerOutcomes: readerOutcomes,
            gitExcludeProbes: []
        )
    }

    private static func gitExcludeProbes(
        projects: [BoundProjectRecord],
        projectValidations: [UUID: Result<BoundProjectSnapshot, BoundProjectIssue>],
        disk: ProjectBindingDiskSnapshot,
        managedLinks: [ManagedProjectLinkSnapshot],
        bindings: [ProjectBindingIntentSnapshot],
        changeSet: ProjectBindingChangeSet,
        mode: ProjectGitExcludeDesiredMode,
        projectPolicyOverrides: [UUID: Bool],
        fileManager: FileManager
    ) -> [GitExcludeProbe] {
        var ownedPathsByProject: [UUID: Set<String>] = [:]
        for ledger in managedLinks {
            guard ManagedProjectLinkCleanupState(rawValue: ledger.cleanupState) != nil,
                  disk.exactObjects[standardizedPath(ledger.linkPath)]
                    == .symbolicLink(rawTargetPath: ledger.lastWrittenTargetPath)
            else { continue }
            ownedPathsByProject[ledger.projectID, default: []]
                .insert(standardizedPath(ledger.linkPath))
        }
        // Config files Skills Manager created. A file that existed before is never excluded.
        // Their paths are canonical (`/private/var`), so they are rebased onto the project root
        // below, which may be spelled `/var`.
        var configPathsByProject: [UUID: Set<String>] = [:]
        for project in projects {
            for path in NativeConfigMarker.createdFiles(project.nativeConfigMarkers)
            where fileManager.fileExists(atPath: path) {
                configPathsByProject[project.id, default: []].insert(path)
            }
        }
        if mode == .planned {
            for operation in changeSet.configOperations where !operation.isBlocked {
                for path in operation.change?.createdFiles ?? [] {
                    configPathsByProject[operation.projectID, default: []].insert(path)
                }
            }
            for create in changeSet.linksToCreate {
                ownedPathsByProject[create.key.projectID, default: []]
                    .insert(standardizedPath(create.linkPath))
            }
            for remove in changeSet.linksToRemove {
                ownedPathsByProject[remove.projectID, default: []]
                    .remove(standardizedPath(remove.linkPath))
            }
        }

        return projects.map { project in
            let validation = projectValidations[project.id] ?? .failure(.projectUnavailable)
            let projectRoot: String
            if case let .success(snapshot) = validation {
                projectRoot = snapshot.resolvedPath
            } else {
                projectRoot = project.path
            }
            let rootComponents = ConfigFileWriter.canonicalURL(URL(fileURLWithPath: projectRoot)).pathComponents
            let configPaths = configPathsByProject[project.id, default: []].compactMap { path -> String? in
                let components = ConfigFileWriter.canonicalURL(URL(fileURLWithPath: path)).pathComponents
                guard components.count > rootComponents.count,
                      Array(components.prefix(rootComponents.count)) == rootComponents else { return nil }
                return URL(fileURLWithPath: projectRoot)
                    .appendingPathComponent(components.dropFirst(rootComponents.count).joined(separator: "/")).path
            }
            let entries = ownedPathsByProject[project.id, default: []].union(configPaths).compactMap { path in
                GitExcludeService.exclusionEntry(
                    forLinkPath: path,
                    projectRootPath: projectRoot
                )
            }
            return GitExcludeService.probe(
                projectID: project.id,
                manageGitExclude: projectPolicyOverrides[project.id] ?? project.manageGitExclude,
                projectValidation: validation,
                desiredEntries: entries,
                affectedProjectIDs: [project.id],
                affectedBindingIDs: bindings.filter { $0.projectID == project.id }.map(\.id),
                fileManager: fileManager
            )
        }.sorted { $0.projectID.uuidString < $1.projectID.uuidString }
    }

    private static func gitExcludeEdit(
        _ fresh: GitExcludeEdit,
        isAuthorizedBy preview: GitExcludeEdit
    ) -> Bool {
        guard fresh.projectID == preview.projectID,
              fresh.kind == preview.kind,
              fresh.repositoryTopLevelPath == preview.repositoryTopLevelPath,
              fresh.commonDirectoryPath == preview.commonDirectoryPath,
              fresh.excludeFilePath == preview.excludeFilePath,
              fresh.affectedProjectIDs == preview.affectedProjectIDs,
              fresh.affectedBindingIDs == preview.affectedBindingIDs,
              fresh.affectedWorktreePaths == preview.affectedWorktreePaths
        else { return false }
        let previewCurrent = Set(markerEntries(preview.expectedMarker))
        let previewDesired = Set(preview.desiredEntries)
        let freshCurrent = Set(markerEntries(fresh.expectedMarker))
        let freshDesired = Set(fresh.desiredEntries)
        let previewAdds = previewDesired.subtracting(previewCurrent)
        let previewRemoves = previewCurrent.subtracting(previewDesired)
        let freshAdds = freshDesired.subtracting(freshCurrent)
        let freshRemoves = freshCurrent.subtracting(freshDesired)
        return freshAdds.isSubset(of: previewAdds)
            && freshRemoves.isSubset(of: previewRemoves)
    }

    private static func gitExcludeProbeRequiresReport(_ probe: GitExcludeProbe) -> Bool {
        switch probe.state {
        case .off, .inSync:
            false
        case .notGitRepository, .needsApply, .markerModifiedExternally,
             .sharedWorktreePolicyBlocked, .accessDenied, .gitUnavailable:
            true
        }
    }

    private static func markerEntries(_ marker: GitExcludeMarkerSnapshot) -> [String] {
        switch marker {
        case .absent: []
        case let .managed(entries): entries
        }
    }

    private static func currentProjectValidation(
        _ projectID: UUID,
        projectRecords: [BoundProjectRecord]
    ) -> Result<BoundProjectSnapshot, BoundProjectIssue> {
        guard let project = projectRecords.first(where: { $0.id == projectID }) else {
            return .failure(.projectUnavailable)
        }
        return BoundProjectSupport.validate(project, otherProjects: projectRecords)
    }

    private static func operationPathIsStillSafe(
        _ operation: ProjectBindingExecutionOperation,
        state: ProjectBindingCurrentExecutionState,
        projectSnapshot: BoundProjectSnapshot,
        compatibility: ProjectBindingCompatibility,
        homeURL: URL
    ) -> Bool {
        switch operation {
        case let .create(create):
            guard let expected = state.graph.links.first(where: { $0.key == create.key }),
                  expected.linkURL.standardizedFileURL.path == standardizedPath(create.linkPath),
                  expected.canonicalSourceURL.standardizedFileURL.path
                    == URL(fileURLWithPath: create.targetPath).standardizedFileURL.path
            else { return false }
            return pathIsInsideCurrentDestination(
                create.linkPath,
                destinationIDs: create.destinationIDs,
                projectSnapshot: projectSnapshot,
                compatibility: compatibility,
                homeURL: homeURL
            )

        case let .retarget(retarget):
            guard let expected = state.graph.links.first(where: { $0.key == retarget.key }),
                  expected.linkURL.standardizedFileURL.path == standardizedPath(retarget.linkPath),
                  expected.canonicalSourceURL.standardizedFileURL.path
                    == URL(fileURLWithPath: retarget.newTargetPath).standardizedFileURL.path
            else { return false }
            return pathIsInsideCurrentDestination(
                retarget.linkPath,
                destinationIDs: retarget.destinationIDs,
                projectSnapshot: projectSnapshot,
                compatibility: compatibility,
                homeURL: homeURL
            )

        case let .remove(remove):
            guard let ledger = state.ledgerRecords.first(where: { $0.id == remove.ledgerID }),
                  ledger.projectID == remove.projectID,
                  ledger.destinationID == remove.destinationID,
                  ledger.skillID == remove.skillID,
                  standardizedPath(ledger.linkPath) == standardizedPath(remove.linkPath),
                  ledger.lastWrittenTargetPath == remove.expectedRawTargetPath
            else { return false }
            return pathIsInsideCurrentDestination(
                remove.linkPath,
                destinationIDs: [ledger.destinationID],
                projectSnapshot: projectSnapshot,
                compatibility: compatibility,
                homeURL: homeURL
            )
        }
    }

    private static func pathIsInsideCurrentDestination(
        _ linkPath: String,
        destinationIDs: [String],
        projectSnapshot: BoundProjectSnapshot,
        compatibility: ProjectBindingCompatibility,
        homeURL: URL
    ) -> Bool {
        let projectURL = URL(fileURLWithPath: projectSnapshot.resolvedPath).standardizedFileURL
        let parentPath = URL(fileURLWithPath: linkPath)
            .standardizedFileURL
            .deletingLastPathComponent().path
        return compatibility.stableProjectDestinations(
            projectURL: projectURL,
            homeURL: homeURL
        ).contains { destination in
            destinationIDs.contains(destination.definition.id)
                && resolvingExistingAncestors(
                    destination.destinationURL.standardizedFileURL
                ).path == parentPath
        }
    }

    private static func resolvingExistingAncestors(_ url: URL) -> URL {
        var existingAncestor = url.standardizedFileURL
        var missingComponents: [String] = []
        while ProjectBindingDiskSnapshot.inspectObject(at: existingAncestor, fileManager: .default) == .missing {
            let parent = existingAncestor.deletingLastPathComponent()
            guard parent.path != existingAncestor.path else { break }
            missingComponents.insert(existingAncestor.lastPathComponent, at: 0)
            existingAncestor = parent
        }
        var resolved = existingAncestor.resolvingSymlinksInPath().standardizedFileURL
        for component in missingComponents {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL
    }

    private static func rawTargetIsInsideLibrary(
        _ rawTargetPath: String,
        linkPath: String,
        libraryRoot: URL
    ) -> Bool {
        let linkURL = URL(fileURLWithPath: linkPath).standardizedFileURL
        let targetURL = rawTargetPath.hasPrefix("/")
            ? URL(fileURLWithPath: rawTargetPath).standardizedFileURL
            : linkURL.deletingLastPathComponent()
                .appendingPathComponent(rawTargetPath)
                .standardizedFileURL
        let rootComponents = resolvingExistingAncestors(
            libraryRoot.standardizedFileURL
        ).pathComponents
        let targetComponents = resolvingExistingAncestors(targetURL).pathComponents
        guard targetComponents.count > rootComponents.count else { return false }
        return Array(targetComponents.prefix(rootComponents.count)) == rootComponents
    }

    @MainActor
    private static func apply(
        _ operation: ProjectBindingExecutionOperation,
        state: ProjectBindingCurrentExecutionState,
        projectSnapshot: BoundProjectSnapshot,
        modelContext: ModelContext,
        fileManager: FileManager,
        authorizedUnresolvedLedgerIDs: Set<UUID>,
        hooks: ProjectBindingExecutionHooks
    ) throws -> ProjectBindingApplicationResult {
        switch operation {
        case let .create(create):
            return try applyCreate(
                create,
                state: state,
                projectSnapshot: projectSnapshot,
                modelContext: modelContext,
                fileManager: fileManager,
                authorizedUnresolvedLedgerIDs: authorizedUnresolvedLedgerIDs,
                hooks: hooks
            )
        case let .remove(remove):
            return try applyRemove(
                remove,
                state: state,
                projectSnapshot: projectSnapshot,
                modelContext: modelContext,
                authorizedUnresolvedLedgerIDs: authorizedUnresolvedLedgerIDs,
                hooks: hooks
            )
        case let .retarget(retarget):
            return try applyRetarget(
                retarget,
                state: state,
                projectSnapshot: projectSnapshot,
                modelContext: modelContext,
                fileManager: fileManager,
                authorizedUnresolvedLedgerIDs: authorizedUnresolvedLedgerIDs,
                hooks: hooks
            )
        }
    }

    @MainActor
    private static func applyCreate(
        _ operation: ProjectLinkCreate,
        state: ProjectBindingCurrentExecutionState,
        projectSnapshot: BoundProjectSnapshot,
        modelContext: ModelContext,
        fileManager: FileManager,
        authorizedUnresolvedLedgerIDs: Set<UUID>,
        hooks: ProjectBindingExecutionHooks
    ) throws -> ProjectBindingApplicationResult {
        let ledger: ManagedProjectLinkRecord?
        if let ledgerID = operation.existingLedgerID {
            guard let existing = state.ledgerRecords.first(where: { $0.id == ledgerID }),
                  existing.projectID == operation.key.projectID,
                  standardizedPath(existing.linkPath) == standardizedPath(operation.linkPath),
                  existing.typedCleanupState == .active
                    || (existing.typedCleanupState == .unresolved
                        && authorizedUnresolvedLedgerIDs.contains(existing.id))
            else { return .skipped(.ledgerChanged) }
            ledger = existing
        } else {
            ledger = nil
        }

        guard ProjectBindingDiskSnapshot.inspectCanonicalSource(
            at: URL(fileURLWithPath: operation.targetPath),
            fileManager: fileManager
        ) == .available else {
            return .skipped(.filesystemChanged)
        }

        let recordID = ledger?.id ?? UUID()
        let debt = ManagedProjectLinkDebtDraft(
            id: recordID,
            projectID: operation.key.projectID,
            destinationID: operation.destinationIDs[0],
            skillID: operation.skillIDs[0],
            linkPath: operation.linkPath,
            lastWrittenTargetPath: operation.targetPath
        )
        return try withVerifiedDestination(
            linkPath: operation.linkPath,
            projectSnapshot: projectSnapshot,
            projectID: operation.key.projectID,
            projectRecords: state.projectRecords,
            createDestinationIfMissing: true
        ) { handle in
            guard inspectObject(handle) == .missing else {
                return .skipped(.filesystemChanged)
            }
            try createExactSymlink(handle, rawTargetPath: operation.targetPath)

            let record = ledger ?? ManagedProjectLinkRecord(
                id: recordID,
                projectID: operation.key.projectID,
                destinationID: operation.destinationIDs[0],
                skillID: operation.skillIDs[0],
                linkPath: operation.linkPath,
                lastWrittenTargetPath: operation.targetPath
            )
            if ledger == nil {
                modelContext.insert(record)
            }
            record.destinationID = operation.destinationIDs[0]
            record.skillID = operation.skillIDs[0]
            record.linkPath = operation.linkPath
            record.lastWrittenTargetPath = operation.targetPath
            record.cleanupState = ManagedProjectLinkCleanupState.active.rawValue
            do {
                try hooks.saveModelContext(modelContext, .createLedger(recordID))
            } catch {
                let originalMessage = error.localizedDescription
                modelContext.rollback()
                let compensationFailure = compensationFailure(
                    for: .create(operation),
                    hooks: hooks
                ) {
                    try removeExactSymlink(handle, rawTargetPath: operation.targetPath)
                }
                let recovery = recoveryAfterCompensation(
                    compensationFailure,
                    debt: debt,
                    modelContext: modelContext,
                    hooks: hooks
                )
                throw ProjectBindingOperationFailure(
                    message: originalMessage,
                    recovery: recovery
                )
            }
            return .succeeded
        }
    }

    @MainActor
    private static func applyRemove(
        _ operation: ProjectLinkRemove,
        state: ProjectBindingCurrentExecutionState,
        projectSnapshot: BoundProjectSnapshot,
        modelContext: ModelContext,
        authorizedUnresolvedLedgerIDs: Set<UUID>,
        hooks: ProjectBindingExecutionHooks
    ) throws -> ProjectBindingApplicationResult {
        guard let ledger = state.ledgerRecords.first(where: { $0.id == operation.ledgerID }),
              ledger.projectID == operation.projectID,
              ledger.destinationID == operation.destinationID,
              ledger.skillID == operation.skillID,
              standardizedPath(ledger.linkPath) == standardizedPath(operation.linkPath),
              ledger.lastWrittenTargetPath == operation.expectedRawTargetPath,
              ledger.typedCleanupState == .active
                || (ledger.typedCleanupState == .unresolved
                    && authorizedUnresolvedLedgerIDs.contains(ledger.id))
        else { return .skipped(.ledgerChanged) }

        let debt = ManagedProjectLinkDebtDraft(
            id: operation.ledgerID,
            projectID: operation.projectID,
            destinationID: operation.destinationID,
            skillID: operation.skillID,
            linkPath: operation.linkPath,
            lastWrittenTargetPath: operation.expectedRawTargetPath
        )
        if operation.linkWasMissing {
            guard try descriptorRelativeLinkIsMissing(
                linkPath: operation.linkPath,
                projectSnapshot: projectSnapshot,
                projectID: operation.projectID,
                projectRecords: state.projectRecords
            ) else {
                return .skipped(.filesystemChanged)
            }
            modelContext.delete(ledger)
            do {
                try hooks.saveModelContext(modelContext, .removeLedger(operation.ledgerID))
                return .succeeded
            } catch {
                let originalMessage = error.localizedDescription
                modelContext.rollback()
                throw ProjectBindingOperationFailure(
                    message: originalMessage,
                    recovery: .none
                )
            }
        }
        return try withVerifiedDestination(
            linkPath: operation.linkPath,
            projectSnapshot: projectSnapshot,
            projectID: operation.projectID,
            projectRecords: state.projectRecords,
            createDestinationIfMissing: false
        ) { handle in
            let observation = inspectObject(handle)
            guard observation == .symbolicLink(rawTargetPath: operation.expectedRawTargetPath) else {
                return .skipped(.filesystemChanged)
            }
            try removeExactSymlink(handle, rawTargetPath: operation.expectedRawTargetPath)

            modelContext.delete(ledger)
            do {
                try hooks.saveModelContext(modelContext, .removeLedger(operation.ledgerID))
            } catch {
                let originalMessage = error.localizedDescription
                modelContext.rollback()
                let compensationFailure = compensationFailure(
                    for: .remove(operation),
                    hooks: hooks
                ) {
                    try restoreExactSymlink(
                        handle,
                        rawTargetPath: operation.expectedRawTargetPath
                    )
                }
                let recovery = recoveryAfterCompensation(
                    compensationFailure,
                    debt: debt,
                    modelContext: modelContext,
                    hooks: hooks
                )
                throw ProjectBindingOperationFailure(
                    message: originalMessage,
                    recovery: recovery
                )
            }
            return .succeeded
        }
    }

    @MainActor
    private static func applyRetarget(
        _ operation: ProjectLinkRetarget,
        state: ProjectBindingCurrentExecutionState,
        projectSnapshot: BoundProjectSnapshot,
        modelContext: ModelContext,
        fileManager: FileManager,
        authorizedUnresolvedLedgerIDs: Set<UUID>,
        hooks: ProjectBindingExecutionHooks
    ) throws -> ProjectBindingApplicationResult {
        guard let ledger = state.ledgerRecords.first(where: { $0.id == operation.ledgerID }),
              ledger.projectID == operation.key.projectID,
              ledger.destinationID == operation.ledgerDestinationID,
              ledger.skillID == operation.ledgerSkillID,
              standardizedPath(ledger.linkPath) == standardizedPath(operation.linkPath),
              ledger.lastWrittenTargetPath == operation.oldRawTargetPath,
              ledger.typedCleanupState == .active
                || (ledger.typedCleanupState == .unresolved
                    && authorizedUnresolvedLedgerIDs.contains(ledger.id))
        else { return .skipped(.ledgerChanged) }
        guard ProjectBindingDiskSnapshot.inspectCanonicalSource(
            at: URL(fileURLWithPath: operation.newTargetPath),
            fileManager: fileManager
        ) == .available else {
            return .skipped(.filesystemChanged)
        }

        return try withVerifiedDestination(
            linkPath: operation.linkPath,
            projectSnapshot: projectSnapshot,
            projectID: operation.key.projectID,
            projectRecords: state.projectRecords,
            createDestinationIfMissing: false
        ) { handle in
            guard inspectObject(handle) == .symbolicLink(rawTargetPath: operation.oldRawTargetPath) else {
                return .skipped(.filesystemChanged)
            }

            try removeExactSymlink(handle, rawTargetPath: operation.oldRawTargetPath)
            do {
                try createExactSymlink(handle, rawTargetPath: operation.newTargetPath)
                ledger.destinationID = operation.destinationIDs[0]
                ledger.skillID = operation.skillIDs[0]
                ledger.lastWrittenTargetPath = operation.newTargetPath
                ledger.cleanupState = ManagedProjectLinkCleanupState.active.rawValue
                try hooks.saveModelContext(modelContext, .retargetLedger(operation.ledgerID))
            } catch {
                let originalMessage = error.localizedDescription
                modelContext.rollback()
                let compensationFailure = compensationFailure(
                    for: .retarget(operation),
                    hooks: hooks
                ) {
                    try restoreRetargetedLink(
                        handle,
                        oldRawTargetPath: operation.oldRawTargetPath,
                        newRawTargetPath: operation.newTargetPath
                    )
                }
                let observedTarget: String
                if inspectObject(handle) == .symbolicLink(rawTargetPath: operation.newTargetPath) {
                    observedTarget = operation.newTargetPath
                } else {
                    observedTarget = operation.oldRawTargetPath
                }
                let debt = ManagedProjectLinkDebtDraft(
                    id: operation.ledgerID,
                    projectID: operation.key.projectID,
                    destinationID: operation.ledgerDestinationID,
                    skillID: operation.ledgerSkillID,
                    linkPath: operation.linkPath,
                    lastWrittenTargetPath: observedTarget
                )
                let recovery = recoveryAfterCompensation(
                    compensationFailure,
                    debt: debt,
                    modelContext: modelContext,
                    hooks: hooks
                )
                throw ProjectBindingOperationFailure(
                    message: originalMessage,
                    recovery: recovery
                )
            }
            return .succeeded
        }
    }

    private static func compensationFailure(
        for operation: ProjectBindingExecutionOperation,
        hooks: ProjectBindingExecutionHooks,
        _ compensate: () throws -> Void
    ) -> String? {
        do {
            try hooks.beforeCompensation(operation)
            try compensate()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    @MainActor
    private static func recoveryAfterCompensation(
        _ compensationFailure: String?,
        debt: ManagedProjectLinkDebtDraft,
        modelContext: ModelContext,
        hooks: ProjectBindingExecutionHooks
    ) -> ProjectBindingFailureRecovery {
        guard let compensationFailure else { return .compensated }
        do {
            let records = try modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
            let record: ManagedProjectLinkRecord
            if let existing = records.first(where: { $0.id == debt.id }) {
                record = existing
            } else {
                record = ManagedProjectLinkRecord(
                    id: debt.id,
                    projectID: debt.projectID,
                    destinationID: debt.destinationID,
                    skillID: debt.skillID,
                    linkPath: debt.linkPath,
                    lastWrittenTargetPath: debt.lastWrittenTargetPath,
                    cleanupState: .unresolved
                )
                modelContext.insert(record)
            }
            record.projectID = debt.projectID
            record.destinationID = debt.destinationID
            record.skillID = debt.skillID
            record.linkPath = debt.linkPath
            record.lastWrittenTargetPath = debt.lastWrittenTargetPath
            record.cleanupState = ManagedProjectLinkCleanupState.unresolved.rawValue
            try hooks.saveModelContext(modelContext, .unresolvedDebt(debt.id))
            return .unresolvedDebt(
                ledgerID: debt.id,
                compensationFailure: compensationFailure
            )
        } catch {
            let persistenceFailure = error.localizedDescription
            modelContext.rollback()
            return .unpersistedDebt(
                attemptedLedgerID: debt.id,
                compensationFailure: compensationFailure,
                persistenceFailure: persistenceFailure
            )
        }
    }

    private static func withVerifiedDestination<T>(
        linkPath: String,
        projectSnapshot: BoundProjectSnapshot,
        projectID: UUID,
        projectRecords: [BoundProjectRecord],
        createDestinationIfMissing: Bool,
        _ body: (ProjectBindingDestinationHandle) throws -> T
    ) throws -> T {
        let standardizedLinkURL = URL(fileURLWithPath: linkPath).standardizedFileURL
        let destinationURL = standardizedLinkURL.deletingLastPathComponent()
        let rootURL = URL(fileURLWithPath: projectSnapshot.resolvedPath).standardizedFileURL
        let rootComponents = rootURL.pathComponents
        let destinationComponents = destinationURL.pathComponents
        guard destinationComponents.count > rootComponents.count,
              Array(destinationComponents.prefix(rootComponents.count)) == rootComponents,
              standardizedLinkURL.lastPathComponent != ".",
              standardizedLinkURL.lastPathComponent != "..",
              !standardizedLinkURL.lastPathComponent.contains("/"),
              !standardizedLinkURL.lastPathComponent.contains("\0"),
              destinationComponents.dropFirst(rootComponents.count).allSatisfy({ component in
                  component != "." && component != ".." && !component.contains("\0")
              })
        else {
            throw ProjectBindingMutationError.unsafePath(linkPath)
        }

        let rootFD = Darwin.open(
            rootURL.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard rootFD >= 0 else {
            throw ProjectBindingMutationError.unsafePath(rootURL.path)
        }
        var openedFDs = [rootFD]
        defer {
            for descriptor in openedFDs.reversed() {
                Darwin.close(descriptor)
            }
        }

        guard case let .success(currentSnapshot) = currentProjectValidation(
            projectID,
            projectRecords: projectRecords
        ), currentSnapshot.resolvedPath == projectSnapshot.resolvedPath,
           currentSnapshot.volumeIdentifier == projectSnapshot.volumeIdentifier,
           currentSnapshot.fileResourceIdentifier == projectSnapshot.fileResourceIdentifier,
           descriptor(rootFD, matchesDirectoryAt: rootURL.path)
        else {
            throw ProjectBindingMutationError.unsafePath(rootURL.path)
        }

        var currentFD = rootFD
        for component in destinationComponents.dropFirst(rootComponents.count) {
            let nextFD = component.withCString { pointer in
                Darwin.openat(
                    currentFD,
                    pointer,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
            }
            if nextFD >= 0 {
                currentFD = nextFD
                openedFDs.append(nextFD)
                continue
            }

            let openError = errno
            guard createDestinationIfMissing, openError == ENOENT else {
                if openError == ELOOP || openError == ENOTDIR {
                    throw ProjectBindingMutationError.unsafePath(destinationURL.path)
                }
                throw ProjectBindingMutationError.filesystemChanged(destinationURL.path)
            }
            let makeResult = component.withCString { pointer in
                Darwin.mkdirat(currentFD, pointer, mode_t(0o755))
            }
            guard makeResult == 0 || errno == EEXIST else {
                throw ProjectBindingMutationError.filesystemChanged(destinationURL.path)
            }
            let createdFD = component.withCString { pointer in
                Darwin.openat(
                    currentFD,
                    pointer,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
            }
            guard createdFD >= 0 else {
                let code = errno
                if code == ELOOP || code == ENOTDIR {
                    throw ProjectBindingMutationError.unsafePath(destinationURL.path)
                }
                throw ProjectBindingMutationError.filesystemChanged(destinationURL.path)
            }
            currentFD = createdFD
            openedFDs.append(createdFD)
        }

        guard descriptor(currentFD, matchesDirectoryAt: destinationURL.path) else {
            throw ProjectBindingMutationError.unsafePath(destinationURL.path)
        }
        return try body(ProjectBindingDestinationHandle(
            directoryFD: currentFD,
            destinationPath: destinationURL.path,
            linkName: standardizedLinkURL.lastPathComponent
        ))
    }

    private static func descriptorRelativeLinkIsMissing(
        linkPath: String,
        projectSnapshot: BoundProjectSnapshot,
        projectID: UUID,
        projectRecords: [BoundProjectRecord]
    ) throws -> Bool {
        let standardizedLinkURL = URL(fileURLWithPath: linkPath).standardizedFileURL
        let destinationURL = standardizedLinkURL.deletingLastPathComponent()
        let rootURL = URL(fileURLWithPath: projectSnapshot.resolvedPath).standardizedFileURL
        let rootComponents = rootURL.pathComponents
        let destinationComponents = destinationURL.pathComponents
        guard destinationComponents.count > rootComponents.count,
              Array(destinationComponents.prefix(rootComponents.count)) == rootComponents,
              standardizedLinkURL.lastPathComponent != ".",
              standardizedLinkURL.lastPathComponent != "..",
              !standardizedLinkURL.lastPathComponent.contains("/"),
              !standardizedLinkURL.lastPathComponent.contains("\0"),
              destinationComponents.dropFirst(rootComponents.count).allSatisfy({ component in
                  component != "." && component != ".." && !component.contains("\0")
              })
        else {
            throw ProjectBindingMutationError.unsafePath(linkPath)
        }

        let rootFD = Darwin.open(
            rootURL.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard rootFD >= 0 else {
            throw ProjectBindingMutationError.unsafePath(rootURL.path)
        }
        var openedFDs = [rootFD]
        defer {
            for descriptor in openedFDs.reversed() {
                Darwin.close(descriptor)
            }
        }

        guard case let .success(currentSnapshot) = currentProjectValidation(
            projectID,
            projectRecords: projectRecords
        ), currentSnapshot.resolvedPath == projectSnapshot.resolvedPath,
           currentSnapshot.volumeIdentifier == projectSnapshot.volumeIdentifier,
           currentSnapshot.fileResourceIdentifier == projectSnapshot.fileResourceIdentifier,
           descriptor(rootFD, matchesDirectoryAt: rootURL.path)
        else {
            throw ProjectBindingMutationError.unsafePath(rootURL.path)
        }

        var currentFD = rootFD
        for component in destinationComponents.dropFirst(rootComponents.count) {
            let nextFD = component.withCString { pointer in
                Darwin.openat(
                    currentFD,
                    pointer,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
                )
            }
            if nextFD >= 0 {
                currentFD = nextFD
                openedFDs.append(nextFD)
                continue
            }
            let code = errno
            if code == ENOENT {
                return true
            }
            if code == ELOOP || code == ENOTDIR {
                throw ProjectBindingMutationError.unsafePath(destinationURL.path)
            }
            throw ProjectBindingMutationError.filesystemChanged(destinationURL.path)
        }

        guard descriptor(currentFD, matchesDirectoryAt: destinationURL.path) else {
            throw ProjectBindingMutationError.unsafePath(destinationURL.path)
        }
        return inspectObject(ProjectBindingDestinationHandle(
            directoryFD: currentFD,
            destinationPath: destinationURL.path,
            linkName: standardizedLinkURL.lastPathComponent
        )) == .missing
    }

    private static func descriptor(_ descriptor: Int32, matchesDirectoryAt path: String) -> Bool {
        var descriptorInfo = stat()
        var pathInfo = stat()
        guard Darwin.fstat(descriptor, &descriptorInfo) == 0,
              Darwin.lstat(path, &pathInfo) == 0,
              descriptorInfo.st_mode & S_IFMT == S_IFDIR,
              pathInfo.st_mode & S_IFMT == S_IFDIR
        else { return false }
        return descriptorInfo.st_dev == pathInfo.st_dev
            && descriptorInfo.st_ino == pathInfo.st_ino
    }

    private static func inspectObject(
        _ handle: ProjectBindingDestinationHandle
    ) -> ProjectFilesystemObjectObservation {
        var info = stat()
        let result = handle.linkName.withCString { pointer in
            Darwin.fstatat(handle.directoryFD, pointer, &info, AT_SYMLINK_NOFOLLOW)
        }
        guard result == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return .missing
            }
            return .unavailable(posixMessage(code))
        }

        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return .directory
        case S_IFLNK:
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) * 4)
            let count = handle.linkName.withCString { pointer in
                Darwin.readlinkat(
                    handle.directoryFD,
                    pointer,
                    &buffer,
                    buffer.count
                )
            }
            guard count >= 0, count < buffer.count else {
                return .unavailable(posixMessage(errno))
            }
            let bytes = buffer.prefix(count).map { UInt8(bitPattern: $0) }
            return .symbolicLink(rawTargetPath: String(decoding: bytes, as: UTF8.self))
        default:
            return .realFile
        }
    }

    private static func createExactSymlink(
        _ handle: ProjectBindingDestinationHandle,
        rawTargetPath: String
    ) throws {
        guard !rawTargetPath.contains("\0") else {
            throw ProjectBindingMutationError.unsafePath(rawTargetPath)
        }
        guard inspectObject(handle) == .missing else {
            throw ProjectBindingMutationError.filesystemChanged(handle.destinationPath)
        }
        let result = rawTargetPath.withCString { targetPointer in
            handle.linkName.withCString { namePointer in
                Darwin.symlinkat(targetPointer, handle.directoryFD, namePointer)
            }
        }
        guard result == 0 else {
            throw ProjectBindingMutationError.filesystemChanged(handle.destinationPath)
        }
        guard inspectObject(handle) == .symbolicLink(rawTargetPath: rawTargetPath) else {
            throw ProjectBindingMutationError.postconditionFailed(handle.destinationPath)
        }
    }

    private static func removeExactSymlink(
        _ handle: ProjectBindingDestinationHandle,
        rawTargetPath: String
    ) throws {
        guard inspectObject(handle) == .symbolicLink(rawTargetPath: rawTargetPath) else {
            throw ProjectBindingMutationError.filesystemChanged(handle.destinationPath)
        }
        let result = handle.linkName.withCString { pointer in
            Darwin.unlinkat(handle.directoryFD, pointer, 0)
        }
        guard result == 0 else {
            throw ProjectBindingMutationError.filesystemChanged(handle.destinationPath)
        }
        guard inspectObject(handle) == .missing else {
            throw ProjectBindingMutationError.postconditionFailed(handle.destinationPath)
        }
    }

    private static func restoreExactSymlink(
        _ handle: ProjectBindingDestinationHandle,
        rawTargetPath: String
    ) throws {
        switch inspectObject(handle) {
        case .symbolicLink(rawTargetPath: rawTargetPath):
            return
        case .missing:
            try createExactSymlink(handle, rawTargetPath: rawTargetPath)
        default:
            throw ProjectBindingMutationError.filesystemChanged(handle.destinationPath)
        }
    }

    private static func restoreRetargetedLink(
        _ handle: ProjectBindingDestinationHandle,
        oldRawTargetPath: String,
        newRawTargetPath: String
    ) throws {
        if inspectObject(handle) == .symbolicLink(rawTargetPath: newRawTargetPath) {
            try removeExactSymlink(handle, rawTargetPath: newRawTargetPath)
        }
        try restoreExactSymlink(handle, rawTargetPath: oldRawTargetPath)
    }

    private static func posixMessage(_ code: Int32) -> String {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription
    }

    @MainActor
    static func protectedProjectLinkPaths(
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> Set<String> {
        let current = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: .current
        )
        return Set(current.graph.links.map {
            physicalLinkPath($0.linkURL)
        }).union(current.ledgerRecords.map {
            physicalLinkPath(URL(fileURLWithPath: $0.linkPath))
        })
    }

    @MainActor
    static func globalMountReaderImpactPreview(
        collectionID: UUID,
        agentID: String,
        desiredMounted: Bool,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        importedPaths: [String: String] = AgentRegistry.storedImportedAgentFolders(),
        previouslyRemovedAgentIDs: Set<String> = [],
        installedCodexVersion: InstalledReaderVersion? = nil,
        fileManager: FileManager = .default
    ) throws -> GlobalMountReaderImpactPreview {
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        guard let collection = collections.first(where: { $0.id == collectionID }) else {
            throw GlobalMountReaderImpactError.collectionNotFound(collectionID)
        }
        guard let agent = AgentRegistry.agent(id: agentID) else {
            throw GlobalMountReaderImpactError.agentNotFound(agentID)
        }

        let current = try currentExecutionState(
            modelContext: modelContext,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            fileManager: fileManager,
            intentProjection: .current
        )
        let globalDestination = AgentRegistry.resolvedSkillsDir(
            for: agent,
            importedPaths: importedPaths
        )
        let physicalGlobalDestination = resolvingExistingAncestors(globalDestination)
        let protectedPaths = Set(current.graph.links.map {
            physicalLinkPath($0.linkURL)
        }).union(current.ledgerRecords.map {
            physicalLinkPath(URL(fileURLWithPath: $0.linkPath))
        })
        let projectProtectedIDs = CollectionSupport.protectedProjectMemberIDs(
            collection: collection,
            skills: skills,
            agentSkillsDir: physicalGlobalDestination,
            protectedLinkPaths: protectedPaths
        )
        let excludedEdges = Set(previouslyRemovedAgentIDs.map {
            CollectionMountIntentEdge(collectionID: collection.id, agentID: $0)
        }).union([CollectionMountIntentEdge(
            collectionID: collection.id,
            agentID: agentID
        )])
        let otherGlobalIntentProtectedIDs = CollectionSupport.protectedMountedMemberIDs(
            atDestinationOf: agentID,
            excluding: excludedEdges,
            collections: collections,
            skills: skills,
            importedPaths: importedPaths,
            nativeEdges: NativeCollectionService.nativeEdges(modelContext: modelContext)
        )
        let protectedIDs = projectProtectedIDs.union(otherGlobalIntentProtectedIDs)
        let changes = try projectedGlobalReaderOutcomeChanges(
            collection: collection,
            desiredMounted: desiredMounted,
            protectedMemberSkillIDs: protectedIDs,
            skills: skills,
            graph: current.graph,
            compatibility: compatibility,
            globalDestinationURL: physicalGlobalDestination,
            canonicalLibraryURL: canonicalLibraryURL,
            homeURL: homeURL,
            installedCodexVersion: installedCodexVersion,
            fileManager: fileManager
        )
        let nativeEdgesNow = NativeCollectionService.nativeEdges(modelContext: modelContext)
        return GlobalMountReaderImpactPreview(
            collectionID: collection.id,
            agentID: agentID,
            desiredMounted: desiredMounted,
            expectedMemberSkillIDs: collection.memberSkillIDs,
            // Native edges are disabled through config, not unmounted, so they are not expected here.
            expectedMountedAgentIDs: collection.mountedAgentIDs.filter {
                !previouslyRemovedAgentIDs.contains($0)
                    && !nativeEdgesNow.contains(CollectionMountIntentEdge(collectionID: collection.id, agentID: $0))
            }.sorted(),
            previouslyRemovedAgentIDs: previouslyRemovedAgentIDs.sorted(),
            resolvedGlobalDestinationPath: physicalGlobalDestination.standardizedFileURL.path,
            protectedProjectMemberSkillIDs: projectProtectedIDs,
            readerOutcomeChanges: changes
        )
    }

    static func assessReaderOutcomes(
        graph: ExpectedProjectGraph,
        compatibility: ProjectBindingCompatibility,
        service: ReaderAssessmentService = ReaderAssessmentService(),
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> [ProjectBindingReaderOutcome] {
        var outcomes: [ProjectBindingReaderOutcome] = []
        for link in graph.links {
            for destinationID in link.destinationIDs {
                for edge in compatibility.stableEdges where edge.destinationID == destinationID {
                    let request = ReaderAssessmentRequest(
                        surfaceID: edge.surfaceID,
                        destinationID: destinationID,
                        projectURL: link.projectRootURL,
                        invocationName: link.key.linkName,
                        canonicalSourceURL: link.canonicalSourceURL,
                        homeURL: homeURL
                    )
                    let diagnostics = try service.assess(request)
                    outcomes.append(ProjectBindingReaderOutcome(
                        key: link.key,
                        bindingIDs: link.bindingIDs,
                        destinationID: destinationID,
                        surfaceID: edge.surfaceID,
                        diagnostics: diagnostics
                    ))
                }
            }
        }
        return outcomes.sorted(by: readerOutcomeLess)
    }

    private static func projectedGlobalReaderOutcomeChanges(
        collection: CollectionRecord,
        desiredMounted: Bool,
        protectedMemberSkillIDs: Set<String>,
        skills: [Skill],
        graph: ExpectedProjectGraph,
        compatibility: ProjectBindingCompatibility,
        globalDestinationURL: URL,
        canonicalLibraryURL: URL,
        homeURL: URL,
        installedCodexVersion: InstalledReaderVersion?,
        fileManager: FileManager
    ) throws -> [ProjectBindingReaderOutcomeChange] {
        let resolution = CollectionSupport.resolveMemberIDs(
            collection.memberSkillIDs,
            skills: skills
        )
        var projectedSourcesByLinkName: [String: URL] = [:]
        for skill in resolution.members {
            let linkName = SymlinkInstaller.sanitize(skill.name)
            guard projectedSourcesByLinkName[linkName] == nil else { continue }
            let canonicalSource = ActivationService.canonicalPath(
                for: skill,
                canonicalDir: canonicalLibraryURL
            ).standardizedFileURL
            let linkURL = globalDestinationURL.appendingPathComponent(linkName)
            let observation = ProjectBindingDiskSnapshot.inspectObject(
                at: linkURL,
                fileManager: fileManager
            )
            if desiredMounted {
                guard observation == .missing else { continue }
            } else {
                guard !protectedMemberSkillIDs.contains(skill.persistenceID),
                      case let .symbolicLink(rawTargetPath) = observation,
                      resolvedRawTarget(
                        rawTargetPath,
                        at: linkURL,
                        pointsTo: canonicalSource
                      )
                else { continue }
            }
            projectedSourcesByLinkName[linkName] = canonicalSource
        }
        guard !projectedSourcesByLinkName.isEmpty else { return [] }
        guard graph.links.contains(where: {
            projectedSourcesByLinkName[$0.key.linkName] != nil
        }) else { return [] }

        var readerSurfaces = AgentRegistry.projectReaderSurfaces
        let legacyCodexDestination = resolvingExistingAncestors(
            AgentRegistry.codexLegacyGlobalDestination.resolve(homeURL: homeURL)
        )
        if globalDestinationURL.standardizedFileURL.path
            == legacyCodexDestination.standardizedFileURL.path {
            let installedVersion = try installedCodexVersion
                ?? ReaderAssessmentService().detectInstalledVersion(
                    surfaceID: "codex-cli",
                    homeURL: homeURL
                )
            switch compatibility.migrationImpactAssessment(
                surfaceID: "codex-cli",
                destinationID: AgentRegistry.codexLegacyGlobalDestination.id,
                installedVersion: installedVersion
            ) {
            case .observed:
                let legacyScope = ReaderScopeDefinition(
                    id: "codex-legacy-user",
                    kind: .user,
                    location: .homeRelative(".codex/skills")
                )
                readerSurfaces = readerSurfaces.map { surface in
                    guard surface.id == "codex-cli" else { return surface }
                    return ProjectReaderSurfaceDefinition(
                        id: surface.id,
                        readerID: surface.readerID,
                        executableName: surface.executableName,
                        versionArguments: surface.versionArguments,
                        scopes: surface.scopes + [legacyScope]
                    )
                }
            case .legacyNotDiscovered:
                break
            case let .unknown(reason):
                throw GlobalMountReaderImpactError.readerImpactUnverified(
                    surfaceID: "codex-cli",
                    destinationID: AgentRegistry.codexLegacyGlobalDestination.id,
                    reason: reason
                )
            }
        }
        let matchingScopes = readerSurfaces.compactMap {
            surface -> (ProjectReaderSurfaceDefinition, [ReaderScopeDefinition])? in
            let scopes = surface.scopes.filter { scope in
                guard let scopeURL = scope.location.resolve(homeURL: homeURL) else {
                    return false
                }
                return resolvingExistingAncestors(scopeURL).standardizedFileURL.path
                    == globalDestinationURL.standardizedFileURL.path
            }
            return scopes.isEmpty ? nil : (surface, scopes)
        }
        guard !matchingScopes.isEmpty else { return [] }
        let service = ReaderAssessmentService(readerSurfaces: readerSurfaces)

        var changes: [ProjectBindingReaderOutcomeChange] = []
        for link in graph.links where projectedSourcesByLinkName[link.key.linkName] != nil {
            let projectedSource = projectedSourcesByLinkName[link.key.linkName]!
            for destinationID in link.destinationIDs.sorted() {
                for (surface, scopes) in matchingScopes {
                    guard compatibility.stableEdges.contains(where: {
                        $0.surfaceID == surface.id && $0.destinationID == destinationID
                    }) else { continue }
                    let baseRequest = ReaderAssessmentRequest(
                        surfaceID: surface.id,
                        destinationID: destinationID,
                        projectURL: link.projectRootURL,
                        invocationName: link.key.linkName,
                        canonicalSourceURL: link.canonicalSourceURL,
                        homeURL: homeURL
                    )
                    let before = try service.assess(baseRequest)
                    let override: ReaderScopeEntryOverride = desiredMounted
                        ? .definition(sourceURL: projectedSource)
                        : .absent
                    let after = try service.assess(ReaderAssessmentRequest(
                        surfaceID: surface.id,
                        destinationID: destinationID,
                        projectURL: link.projectRootURL,
                        invocationName: link.key.linkName,
                        canonicalSourceURL: link.canonicalSourceURL,
                        homeURL: homeURL,
                        scopeEntryOverrides: Dictionary(
                            uniqueKeysWithValues: scopes.map { ($0.id, override) }
                        )
                    ))
                    guard before != after else { continue }
                    changes.append(ProjectBindingReaderOutcomeChange(
                        key: link.key,
                        bindingIDs: link.bindingIDs,
                        destinationID: destinationID,
                        surfaceID: surface.id,
                        before: before,
                        after: after
                    ))
                }
            }
        }
        return changes.sorted { lhs, rhs in
            if lhs.key != rhs.key { return lhs.key < rhs.key }
            if lhs.destinationID != rhs.destinationID {
                return lhs.destinationID < rhs.destinationID
            }
            return lhs.surfaceID < rhs.surfaceID
        }
    }

    private static func physicalLinkPath(_ linkURL: URL) -> String {
        linkURL.deletingLastPathComponent()
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .appendingPathComponent(linkURL.lastPathComponent)
            .standardizedFileURL.path
    }

    private static func observation(
        for link: ExpectedProjectLink,
        disk: ProjectBindingDiskSnapshot
    ) -> ProjectLinkObservation {
        guard let destination = disk.destinations[link.key.physicalDestinationPath] else {
            return ProjectLinkObservation(
                disk.exactObjects[link.linkURL.standardizedFileURL.path] ?? .missing
            )
        }
        switch destination.state {
        case .missing:
            return .missing
        case .notDirectory:
            return .destinationIsNotDirectory
        case let .unavailable(reason):
            return .unavailable(reason)
        case let .available(entries):
            let matches = entries.filter { $0.name == link.key.linkName }
            if matches.count > 1 {
                return .directoryNameCollision(matches.map(\.name).sorted())
            }
            return ProjectLinkObservation(
                matches.first?.object
                    ?? disk.exactObjects[link.linkURL.standardizedFileURL.path]
                    ?? .missing
            )
        }
    }

    /// `resolvingLinks` only for a link Skills Manager wrote: a user's own link that reaches the
    /// Skill through another link stays a wrong-source conflict, never an adoptable one.
    private static func rawTarget(
        _ rawTargetPath: String,
        at linkURL: URL,
        pointsTo expectedURL: URL,
        resolvingLinks: Bool = false
    ) -> Bool {
        let target: URL
        if rawTargetPath.hasPrefix("/") {
            target = URL(fileURLWithPath: rawTargetPath)
        } else {
            target = linkURL.deletingLastPathComponent().appendingPathComponent(rawTargetPath)
        }
        return target.standardizedFileURL.path == expectedURL.standardizedFileURL.path
            || resolvingLinks && target.resolvingSymlinksInPath().standardizedFileURL.path
                == expectedURL.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Global Mount uses resolved target equivalence when deciding whether it owns a link.
    /// Its Reader-impact projection must use the same rule or a relative/aliased symlink
    /// could be removed without the preview reporting the resulting Reader change.
    private static func resolvedRawTarget(
        _ rawTargetPath: String,
        at linkURL: URL,
        pointsTo expectedURL: URL
    ) -> Bool {
        let target: URL
        if rawTargetPath.hasPrefix("/") {
            target = URL(fileURLWithPath: rawTargetPath)
        } else {
            target = linkURL.deletingLastPathComponent().appendingPathComponent(rawTargetPath)
        }
        return target.resolvingSymlinksInPath().standardizedFileURL.path
            == expectedURL.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func createOperation(
        _ link: ExpectedProjectLink,
        existingLedgerID: UUID?
    ) -> ProjectLinkCreate {
        ProjectLinkCreate(
            key: link.key,
            linkPath: link.linkURL.path,
            targetPath: link.canonicalSourceURL.path,
            bindingIDs: link.bindingIDs,
            destinationIDs: link.destinationIDs,
            skillIDs: link.skillIDs,
            existingLedgerID: existingLedgerID
        )
    }

    private static func physicalConflict(
        _ link: ExpectedProjectLink,
        kind: ProjectBindingConflictKind
    ) -> ProjectBindingConflict {
        ProjectBindingConflict(
            projectID: link.key.projectID,
            bindingIDs: link.bindingIDs,
            destinationIDs: link.destinationIDs,
            skillIDs: link.skillIDs,
            linkPath: link.linkURL.path,
            kind: kind
        )
    }

    private static func debtReason(
        for ledger: ManagedProjectLinkSnapshot
    ) -> UnresolvedOwnedLinkReason? {
        switch ManagedProjectLinkCleanupState(rawValue: ledger.cleanupState) {
        case .active:
            return nil
        case .unresolved:
            return .cleanupDebt
        case nil:
            return .unknownCleanupState(ledger.cleanupState)
        }
    }

    private static func unresolvedLink(
        _ ledger: ManagedProjectLinkSnapshot,
        reason: UnresolvedOwnedLinkReason
    ) -> UnresolvedOwnedProjectLink {
        UnresolvedOwnedProjectLink(
            ledgerID: ledger.id,
            projectID: ledger.projectID,
            linkPath: standardizedPath(ledger.linkPath),
            reason: reason
        )
    }

    private static func uniqueStrings(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private static func lifecycleOperationPaths(
        currentGraph: ExpectedProjectGraph,
        projectedGraph: ExpectedProjectGraph,
        currentConflicts: [ProjectBindingConflict],
        projectedConflicts: [ProjectBindingConflict],
        affectedBindingIDs: Set<UUID>,
        affectedSkillIDs: Set<String>,
        candidateLedgerIDs: Set<UUID>,
        ledgers: [ManagedProjectLinkRecord]
    ) -> [String] {
        let graphPaths = (currentGraph.links + projectedGraph.links).compactMap { link -> String? in
            let bindingMatches = !affectedBindingIDs.isDisjoint(with: link.bindingIDs)
            let skillMatches = !affectedSkillIDs.isDisjoint(with: link.skillIDs)
            guard bindingMatches || skillMatches else { return nil }
            return standardizedPath(link.linkURL.path)
        }
        let ledgerPaths = ledgers.compactMap { ledger in
            candidateLedgerIDs.contains(ledger.id)
                ? standardizedPath(ledger.linkPath)
                : nil
        }
        let conflictPaths = (currentConflicts + projectedConflicts).compactMap {
            conflict -> String? in
            let bindingMatches = !affectedBindingIDs.isDisjoint(with: conflict.bindingIDs)
            let skillMatches = !affectedSkillIDs.isDisjoint(with: conflict.skillIDs)
            guard bindingMatches || skillMatches,
                  let path = conflict.linkPath
            else { return nil }
            return standardizedPath(path)
        }
        return Array(Set(graphPaths + ledgerPaths + conflictPaths)).sorted()
    }

    private static func lifecycleCandidateLedgerIDs(
        bindings: [ProjectBindingIntentSnapshot],
        collections: [CollectionRecord],
        ledgers: [ManagedProjectLinkRecord],
        projectedGraph: ExpectedProjectGraph,
        restrictingSkillIDs: Set<String> = [],
        remainingBindings: [ProjectBindingIntentSnapshot],
        projectedCollections: [ProjectBindingCollectionSnapshot]
    ) -> [UUID] {
        let collectionsByID = firstValues(collections, identifiedBy: \.id)
        let projectedCollectionsByID = firstValues(
            projectedCollections,
            identifiedBy: \.id
        )
        let expectedPaths = Set(projectedGraph.links.map { link in
            LedgerPathKey(
                projectID: link.key.projectID,
                path: standardizedPath(link.linkURL.path)
            )
        })
        let unavailableProjectIDs = Set(projectedGraph.unavailableProjects.map(\.projectID))

        return ledgers.compactMap { ledger -> UUID? in
            let directlyMatchesRestrictedSkill = restrictingSkillIDs.contains(ledger.skillID)
            let isInAffectedBinding = bindings.contains { binding in
                guard binding.projectID == ledger.projectID,
                      binding.destinationIDs.contains(ledger.destinationID),
                      let collection = collectionsByID[binding.collectionID]
                else { return false }
                return collection.memberSkillIDs.contains(ledger.skillID)
                    || restrictingSkillIDs.contains(ledger.skillID)
            }
            guard isInAffectedBinding || directlyMatchesRestrictedSkill else { return nil }
            let key = LedgerPathKey(
                projectID: ledger.projectID,
                path: standardizedPath(ledger.linkPath)
            )
            guard !expectedPaths.contains(key) else { return nil }

            if unavailableProjectIDs.contains(ledger.projectID) {
                let mayStillBeReferenced = remainingBindings.contains { binding in
                    guard binding.projectID == ledger.projectID,
                          let collection = projectedCollectionsByID[binding.collectionID]
                    else { return false }
                    return collection.memberSkillIDs.contains(ledger.skillID)
                }
                guard !mayStillBeReferenced else { return nil }
            }
            return ledger.id
        }.sorted(by: uuidLess)
    }

    @MainActor
    private static func requireExactBindingIntents(
        _ snapshots: [ProjectBindingIntentSnapshot],
        modelContext: ModelContext
    ) throws {
        let records = try modelContext.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
        let currentByID = firstValues(
            records.map(ProjectBindingIntentSnapshot.init),
            identifiedBy: \.id
        )
        guard snapshots.allSatisfy({ currentByID[$0.id] == $0 }) else {
            throw ProjectBindingExecutionError.bindingSetChanged
        }
    }

    @MainActor
    private static func requireExactCollectionBindingSet(
        collectionID: UUID,
        snapshots: [ProjectBindingIntentSnapshot],
        modelContext: ModelContext
    ) throws {
        let current = try modelContext.fetch(
            FetchDescriptor<ProjectCollectionBindingRecord>()
        ).filter { $0.collectionID == collectionID }
            .map(ProjectBindingIntentSnapshot.init)
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let expected = snapshots.sorted { $0.id.uuidString < $1.id.uuidString }
        guard current == expected else {
            throw ProjectBindingExecutionError.bindingSetChanged
        }
    }

    @MainActor
    private static func requireCurrentLibrarySkillPreview(
        _ preview: ProjectLibrarySkillDeletionPreview,
        modelContext: ModelContext,
        allowingCleanupProgress: Bool = false
    ) throws {
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        let affectedIDs = Set(preview.affectedCollectionIDs)
        let currentlyReferencing = Set(collections.compactMap { collection -> UUID? in
            collection.memberSkillIDs.contains(preview.skillID)
                || collection.memberSkillIDs.contains(preview.legacySkillID)
                ? collection.id
                : nil
        })
        if let unexpected = currentlyReferencing.subtracting(affectedIDs).first {
            throw ProjectBindingExecutionError.collectionChanged(unexpected)
        }
        for collectionID in preview.affectedCollectionIDs {
            guard let collection = collections.first(where: { $0.id == collectionID }),
                  collection.memberSkillIDs
                    == preview.expectedMembersByCollection[collectionID]
            else {
                throw ProjectBindingExecutionError.collectionMembersChanged(collectionID)
            }
        }
        let affectedCollectionIDs = Set(preview.affectedCollectionIDs)
        let currentBindings = try modelContext.fetch(
            FetchDescriptor<ProjectCollectionBindingRecord>()
        ).filter { affectedCollectionIDs.contains($0.collectionID) }
            .map(ProjectBindingIntentSnapshot.init)
            .sorted { $0.id.uuidString < $1.id.uuidString }
        guard currentBindings == preview.affectedBindings else {
            throw ProjectBindingExecutionError.bindingSetChanged
        }
        let affectedSkillIDs = Set([preview.skillID, preview.legacySkillID])
        let allCurrentLedgers = try modelContext.fetch(
            FetchDescriptor<ManagedProjectLinkRecord>()
        ).map(ManagedProjectLinkSnapshot.init)
            .sorted { $0.id.uuidString < $1.id.uuidString }
        if allowingCleanupProgress {
            let expectedByID = firstValues(preview.affectedLedgers, identifiedBy: \.id)
            let candidateIDs = Set(preview.candidateLedgerIDs)
            let currentByID = firstValues(allCurrentLedgers, identifiedBy: \.id)
            let retargetsByLedgerID = firstValues(
                preview.changeSet.linksToRetarget,
                identifiedBy: \.ledgerID
            )
            guard allCurrentLedgers.allSatisfy({ current in
                !affectedSkillIDs.contains(current.skillID)
                    || expectedByID[current.id] != nil
            }) else {
                throw ProjectBindingExecutionError.debtSetChanged
            }
            for expected in preview.affectedLedgers {
                guard let current = currentByID[expected.id] else {
                    guard candidateIDs.contains(expected.id) else {
                        throw ProjectBindingExecutionError.debtSetChanged
                    }
                    continue
                }
                if current == expected { continue }
                let unresolvedOriginal = candidateIDs.contains(current.id)
                    && current.projectID == expected.projectID
                        && current.destinationID == expected.destinationID
                        && current.skillID == expected.skillID
                        && standardizedPath(current.linkPath)
                            == standardizedPath(expected.linkPath)
                        && current.lastWrittenTargetPath == expected.lastWrittenTargetPath
                        && current.cleanupState
                            == ManagedProjectLinkCleanupState.unresolved.rawValue
                if unresolvedOriginal { continue }
                if let retarget = retargetsByLedgerID[current.id],
                   let destinationID = retarget.destinationIDs.first,
                   let skillID = retarget.skillIDs.first,
                   current.projectID == retarget.key.projectID,
                   current.destinationID == destinationID,
                   current.skillID == skillID,
                   standardizedPath(current.linkPath)
                    == standardizedPath(retarget.linkPath),
                   current.lastWrittenTargetPath == retarget.newTargetPath,
                   current.cleanupState == ManagedProjectLinkCleanupState.active.rawValue {
                    continue
                }
                throw ProjectBindingExecutionError.debtSetChanged
            }
        } else if allCurrentLedgers.filter({
            affectedSkillIDs.contains($0.skillID)
        }) != preview.affectedLedgers {
            throw ProjectBindingExecutionError.debtSetChanged
        }
    }

    @MainActor
    private static func deleteExactBindingIntents(
        _ snapshots: [ProjectBindingIntentSnapshot],
        modelContext: ModelContext,
        hooks: ProjectBindingExecutionHooks,
        save: Bool = true
    ) throws {
        let records = try modelContext.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
        for snapshot in snapshots {
            guard let record = records.first(where: { $0.id == snapshot.id }),
                  ProjectBindingIntentSnapshot(record) == snapshot
            else {
                throw ProjectBindingExecutionError.bindingSetChanged
            }
            modelContext.delete(record)
        }
        guard save else { return }
        do {
            try hooks.saveModelContext(
                modelContext,
                .removeBindingIntents(snapshots.map(\.id))
            )
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    /// Force Forget for native destinations: drop the project ledger rows no remaining binding
    /// needs. Files are not touched; the entries become the user's.
    @MainActor
    private static func forgetConfigEntries(
        of forgotten: [ProjectBindingIntentSnapshot],
        modelContext: ModelContext
    ) throws {
        let forgottenIDs = Set(forgotten.map(\.id))
        let remaining = try modelContext.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
            .filter { !forgottenIDs.contains($0.id) }
        let rows = try modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>())
        for binding in forgotten {
            for harnessID in binding.destinationIDs.compactMap(NativeProjectDestination.harnessID(from:)) {
                let destination = NativeProjectDestination.id(harnessID: harnessID)
                let stillBound = remaining.contains {
                    $0.projectID == binding.projectID && $0.collectionID == binding.collectionID
                        && $0.destinationIDs.contains(destination)
                }
                guard !stillBound else { continue }
                for row in rows where row.scope == "project" && row.projectID == binding.projectID
                    && row.collectionID == binding.collectionID && row.harnessID == harnessID {
                    modelContext.delete(row)
                }
            }
        }
    }

    @MainActor
    @discardableResult
    private static func pruneEmptyProjects(
        projectIDs: Set<UUID>,
        excludingBindingIDs: Set<UUID>,
        excludingLedgerIDs: Set<UUID>,
        modelContext: ModelContext
    ) throws -> [UUID] {
        let projects = try modelContext.fetch(FetchDescriptor<BoundProjectRecord>())
        let bindings = try modelContext.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
            .filter { !excludingBindingIDs.contains($0.id) }
        let ledgers = try modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
            .filter { !excludingLedgerIDs.contains($0.id) }
        // A project whose config still holds an owned entry keeps its record: the entry needs
        // the project root to be removed later.
        let configRows = try modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>())
        let configProjectIDs = configRows.filter { $0.scope == "project" }.compactMap(\.projectID)
        let referencedProjectIDs = Set(bindings.map(\.projectID) + ledgers.map(\.projectID) + configProjectIDs)
        let removedIDs = projects.compactMap { project -> UUID? in
            guard projectIDs.contains(project.id),
                  !referencedProjectIDs.contains(project.id)
            else { return nil }
            modelContext.delete(project)
            return project.id
        }
        // Amp copies of user-level items in a project the app no longer tracks: forget them.
        // The items stay in the file, which the user owns again.
        let removed = Set(removedIDs)
        for row in configRows where row.scope == AmpNativeAdapter.projectMirrorScope {
            if let projectID = row.projectID, removed.contains(projectID) { modelContext.delete(row) }
        }
        return removedIDs.sorted(by: uuidLess)
    }

    static func lifecycleExecutionNeedsAttention(
        _ report: ProjectBindingExecutionReport
    ) -> Bool {
        guard report.postExecutionProbeFailure == nil,
              let remaining = report.postExecutionChangeSet,
              remaining.linksToCreate.isEmpty,
              remaining.linksToRemove.isEmpty,
              remaining.linksToRetarget.isEmpty,
              remaining.conflicts.isEmpty,
              remaining.unavailableProjects.isEmpty,
              remaining.unresolvedOwnedLinks.isEmpty,
              // A skipped or failed config operation is still planned afterwards. A failed
              // follow-up CLI call is only a warning: the config entry itself is done.
              remaining.configOperations.isEmpty,
              remaining.gitExcludeProbes.allSatisfy({
                  !gitExcludeNeedsAttention($0.state)
              })
        else { return true }
        return false
    }

    static func gitExcludeNeedsAttention(_ state: GitExcludeState) -> Bool {
        switch state {
        case .off, .notGitRepository, .inSync:
            false
        case .needsApply,
             .markerModifiedExternally,
             .sharedWorktreePolicyBlocked,
             .accessDenied,
             .gitUnavailable:
            true
        }
    }

    private static func lifecycleCleanupCompleted(
        _ report: ProjectBindingExecutionReport
    ) -> Bool {
        !lifecycleExecutionNeedsAttention(report)
    }

    private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func uuidLess(_ lhs: UUID, _ rhs: UUID) -> Bool {
        lhs.uuidString < rhs.uuidString
    }

    private static func conflictLess(_ lhs: ProjectBindingConflict, _ rhs: ProjectBindingConflict) -> Bool {
        let left = [
            lhs.projectID?.uuidString ?? "",
            lhs.linkPath ?? "",
            lhs.bindingIDs.first?.uuidString ?? "",
            String(describing: lhs.kind),
        ].joined(separator: "|")
        let right = [
            rhs.projectID?.uuidString ?? "",
            rhs.linkPath ?? "",
            rhs.bindingIDs.first?.uuidString ?? "",
            String(describing: rhs.kind),
        ].joined(separator: "|")
        return left < right
    }

    private static func removalLess(_ lhs: ProjectLinkRemove, _ rhs: ProjectLinkRemove) -> Bool {
        if lhs.projectID != rhs.projectID {
            return lhs.projectID.uuidString < rhs.projectID.uuidString
        }
        if lhs.linkPath != rhs.linkPath {
            return lhs.linkPath < rhs.linkPath
        }
        return lhs.ledgerID.uuidString < rhs.ledgerID.uuidString
    }

    private static func unresolvedLess(
        _ lhs: UnresolvedOwnedProjectLink,
        _ rhs: UnresolvedOwnedProjectLink
    ) -> Bool {
        if lhs.projectID != rhs.projectID {
            return lhs.projectID.uuidString < rhs.projectID.uuidString
        }
        if lhs.linkPath != rhs.linkPath {
            return lhs.linkPath < rhs.linkPath
        }
        return lhs.ledgerID.uuidString < rhs.ledgerID.uuidString
    }

    private static func readerOutcomeLess(
        _ lhs: ProjectBindingReaderOutcome,
        _ rhs: ProjectBindingReaderOutcome
    ) -> Bool {
        if lhs.key != rhs.key {
            return lhs.key < rhs.key
        }
        if lhs.destinationID != rhs.destinationID {
            return lhs.destinationID < rhs.destinationID
        }
        return lhs.surfaceID < rhs.surfaceID
    }

    private static func firstValues<Element, ID: Hashable>(
        _ values: [Element],
        identifiedBy keyPath: KeyPath<Element, ID>
    ) -> [ID: Element] {
        values.reduce(into: [:]) { result, value in
            let id = value[keyPath: keyPath]
            if result[id] == nil {
                result[id] = value
            }
        }
    }
}

private enum ProjectLinkObservation {
    case missing
    case symbolicLink(rawTargetPath: String)
    case realObject
    case destinationIsNotDirectory
    case directoryNameCollision([String])
    case unavailable(String)

    init(_ observation: ProjectFilesystemObjectObservation) {
        switch observation {
        case .missing:
            self = .missing
        case let .symbolicLink(rawTargetPath):
            self = .symbolicLink(rawTargetPath: rawTargetPath)
        case .realFile, .directory:
            self = .realObject
        case let .unavailable(reason):
            self = .unavailable(reason)
        }
    }
}

private struct ExpectedCandidate {
    let bindingID: UUID
    let destinationID: String
    let skillID: String
    let canonicalSourceURL: URL
    let sourceIdentity: String
    let projectRootURL: URL
    let volumeSupportsCaseSensitiveNames: Bool
}

private struct UnavailableAccumulator {
    var reason: ProjectUnavailableReason
    var bindingIDs = Set<UUID>()
}

private struct LedgerPathKey: Hashable, Comparable {
    let projectID: UUID
    let path: String

    static func < (lhs: LedgerPathKey, rhs: LedgerPathKey) -> Bool {
        if lhs.projectID != rhs.projectID {
            return lhs.projectID.uuidString < rhs.projectID.uuidString
        }
        return lhs.path < rhs.path
    }
}

private extension ProjectBindingConflictKind {
    var preventsStaleRemoval: Bool {
        switch self {
        case .missingCollection, .missingSkill, .unsupportedDestination:
            true
        case .differentCanonicalSources,
             .canonicalSourceMissing,
             .canonicalSourceUnavailable,
             .destinationUnavailable,
             .destinationIsNotDirectory,
             .directoryNameCollision,
             .realObject,
             .wrongSourceSymlink,
             .unownedCanonicalLink:
            false
        }
    }
}
