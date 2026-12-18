import Darwin
import Foundation
import SwiftData

enum LegacyMountMigrationPhase: Equatable, Sendable {
    case createOfficialLinks
    case cleanupLegacyLinks
}

struct LegacyMountCollectionSnapshot: Equatable, Sendable {
    let id: UUID
    let memberSkillIDs: [String]
    let mountedAgentIDs: [String]

    /// Native edges are left out: they load from harness config and hold no links.
    init(_ record: CollectionRecord, nativeEdges: Set<CollectionMountIntentEdge> = []) {
        id = record.id
        memberSkillIDs = record.memberSkillIDs
        mountedAgentIDs = record.mountedAgentIDs.filter {
            !nativeEdges.contains(CollectionMountIntentEdge(collectionID: record.id, agentID: $0))
        }
    }
}

struct LegacyMountIntentReference: Equatable, Hashable, Sendable {
    let collectionID: UUID
    let agentID: String
    let skillID: String
}

struct LegacyMountLinkChange: Equatable, Sendable {
    let linkName: String
    let canonicalTargetPath: String
    let legacyLinkPath: String
    let expectedLegacyRawTargetPath: String
    let officialLinkPath: String
    let references: [LegacyMountIntentReference]
}

enum LegacyMountConflictReason: Equatable, Sendable {
    case missingLibraryMember(String)
    case canonicalTargetOutsideLibrary
    case canonicalContentUnavailable
    case sanitizedNameCollision
    case legacyObjectChanged
    case officialObjectConflict
}

struct LegacyMountConflict: Equatable, Sendable {
    let linkPath: String?
    let skillIDs: [String]
    let reason: LegacyMountConflictReason
}

enum LegacyMountPreservationReason: Equatable, Sendable {
    case releaseGateBlocked
    case unknownReaderImpact(String)
    case officialLinkNotReady
    case referencedAtLegacyDestination
    /// An import left this link where the Skill used to live; agents still read it there.
    case importBackLink
}

struct LegacyMountPreservation: Equatable, Sendable {
    let linkPath: String
    let reason: LegacyMountPreservationReason
}

struct LegacyReaderImpactEntry: Equatable, Sendable {
    let reader: GlobalSkillReaderDefinition
    let affectedLinkNames: [String]
    let evidenceSummary: String
}

struct LegacyReaderImpact: Equatable, Sendable {
    let willBecomeDiscoverableBy: [LegacyReaderImpactEntry]
    let mayStopBeingDiscoverableBy: [LegacyReaderImpactEntry]
    let mayCreateDuplicateDiscoveryIn: [LegacyReaderImpactEntry]
    let unknown: [LegacyReaderImpactEntry]
    let cleanupAuthorized: Bool
}

struct LegacyMountMigrationChangeSet: Equatable, Sendable {
    let phase: LegacyMountMigrationPhase
    let releaseGateSatisfied: Bool
    let legacyDestinationPath: String
    let officialDestinationPath: String
    let linksToCreate: [LegacyMountLinkChange]
    let legacyLinksToRemove: [LegacyMountLinkChange]
    let alreadySatisfied: [LegacyMountLinkChange]
    let conflicts: [LegacyMountConflict]
    let preservedLegacyLinks: [LegacyMountPreservation]
    let readerImpact: LegacyReaderImpact
}

enum LegacyMountMigrationSkipReason: Equatable, Sendable {
    case stalePreview
    case conflict
    case readerImpactUnknown
    case postconditionFailed
    case revalidationFailed(String)
    case executionFailed(String)
}

struct LegacyMountMigrationSkipped: Equatable, Sendable {
    let linkPath: String
    let reason: LegacyMountMigrationSkipReason
}

struct LegacyMountMigrationReport: Equatable, Sendable {
    var changed: [String] = []
    var alreadySatisfied: [String] = []
    var skipped: [LegacyMountMigrationSkipped] = []
    var compensated: [String] = []
    var rollbackFailures: [String] = []
}

struct LegacyMountMigrationHooks {
    var beforeMutation: (LegacyMountLinkChange) throws -> Void = { _ in }
    var afterCreate: (LegacyMountLinkChange) throws -> Void = { _ in }
}

enum LegacyMountMigrationService {
    private static let legacyAgentID = "codex"
    private static let stableGateSurfaces: Set<String> = [
        "claude-code-cli",
        "codex-cli",
    ]

    @MainActor
    static func preview(
        phase: LegacyMountMigrationPhase,
        modelContext: ModelContext,
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        importedPaths: [String: String] = AgentRegistry.storedImportedAgentFolders(),
        installedReaderVersion: InstalledReaderVersion? = nil,
        releaseGateOverride: Bool? = nil,
        fileManager: FileManager = .default
    ) throws -> LegacyMountMigrationChangeSet {
        let nativeEdges = NativeCollectionService.nativeEdges(modelContext: modelContext)
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
            .map { LegacyMountCollectionSnapshot($0, nativeEdges: nativeEdges) }
        let installedVersion = try installedReaderVersion
            ?? ReaderAssessmentService().detectInstalledVersion(
                surfaceID: "codex-cli",
                homeURL: homeURL
            )
        let gateSatisfied = releaseGateOverride ?? stableGateSurfaces.isSubset(
            of: Set(compatibility.stableEdges.map(\.surfaceID))
        )
        return plan(
            phase: phase,
            collections: collections,
            skills: skills,
            compatibility: compatibility,
            installedReaderVersion: installedVersion,
            releaseGateSatisfied: gateSatisfied,
            homeURL: homeURL,
            canonicalLibraryURL: canonicalLibraryURL,
            importedPaths: importedPaths,
            fileManager: fileManager
        )
    }

    static func plan(
        phase: LegacyMountMigrationPhase,
        collections: [LegacyMountCollectionSnapshot],
        skills: [Skill],
        compatibility: ProjectBindingCompatibility,
        installedReaderVersion: InstalledReaderVersion,
        releaseGateSatisfied: Bool,
        homeURL: URL,
        canonicalLibraryURL: URL,
        importedPaths: [String: String] = [:],
        fileManager: FileManager = .default
    ) -> LegacyMountMigrationChangeSet {
        let legacyDestination = AgentRegistry.codexLegacyGlobalDestination
            .resolve(homeURL: homeURL)
            .standardizedFileURL
        let officialDestination = AgentRegistry.codexCanonicalGlobalDestination
            .resolve(homeURL: homeURL)
            .standardizedFileURL
        let installedVersions = ["codex-cli": installedReaderVersion]
        let oldReaderAssessment = compatibility.migrationReaderSetAssessment(
            destinationID: AgentRegistry.codexLegacyGlobalDestination.id,
            installedVersions: installedVersions
        )
        let newReaderAssessment = compatibility.migrationReaderSetAssessment(
            destinationID: AgentRegistry.codexCanonicalGlobalDestination.id,
            installedVersions: installedVersions
        )

        var candidates: [String: [LegacyCandidate]] = [:]
        var conflicts: [LegacyMountConflict] = []
        for collection in collections where collection.mountedAgentIDs.contains(legacyAgentID) {
            let resolution = CollectionSupport.resolveMemberIDs(
                collection.memberSkillIDs,
                skills: skills
            )
            conflicts += resolution.missingIDs.map {
                LegacyMountConflict(
                    linkPath: nil,
                    skillIDs: [$0],
                    reason: .missingLibraryMember($0)
                )
            }
            for skill in resolution.members {
                let linkName = SymlinkInstaller.sanitize(skill.name)
                let canonicalTarget = ActivationService.canonicalPath(
                    for: skill,
                    canonicalDir: canonicalLibraryURL
                ).standardizedFileURL
                let reference = LegacyMountIntentReference(
                    collectionID: collection.id,
                    agentID: legacyAgentID,
                    skillID: skill.persistenceID
                )
                candidates[linkName, default: []].append(LegacyCandidate(
                    linkName: linkName,
                    canonicalTargetURL: canonicalTarget,
                    reference: reference
                ))
            }
        }

        var managedChanges: [LegacyMountLinkChange] = []
        for linkName in candidates.keys.sorted() {
            let group = candidates[linkName, default: []]
            let targets = Set(group.map { $0.canonicalTargetURL.path })
            if targets.count != 1 {
                conflicts.append(LegacyMountConflict(
                    linkPath: legacyDestination.appendingPathComponent(linkName).path,
                    skillIDs: group.map(\.reference.skillID).sorted(),
                    reason: .sanitizedNameCollision
                ))
                continue
            }
            guard let target = group.first?.canonicalTargetURL else { continue }
            guard isInside(target, root: canonicalLibraryURL) else {
                conflicts.append(LegacyMountConflict(
                    linkPath: legacyDestination.appendingPathComponent(linkName).path,
                    skillIDs: group.map(\.reference.skillID).sorted(),
                    reason: .canonicalTargetOutsideLibrary
                ))
                continue
            }
            guard ProjectBindingDiskSnapshot.inspectCanonicalSource(
                at: target,
                fileManager: fileManager
            ) == .available else {
                conflicts.append(LegacyMountConflict(
                    linkPath: legacyDestination.appendingPathComponent(linkName).path,
                    skillIDs: group.map(\.reference.skillID).sorted(),
                    reason: .canonicalContentUnavailable
                ))
                continue
            }
            let legacyLink = legacyDestination.appendingPathComponent(linkName)
            switch ProjectBindingDiskSnapshot.inspectObject(at: legacyLink, fileManager: fileManager) {
            case let .symbolicLink(rawTargetPath) where rawTargetPath == target.path:
                managedChanges.append(LegacyMountLinkChange(
                    linkName: linkName,
                    canonicalTargetPath: target.path,
                    legacyLinkPath: legacyLink.path,
                    expectedLegacyRawTargetPath: rawTargetPath,
                    officialLinkPath: officialDestination.appendingPathComponent(linkName).path,
                    references: Array(Set(group.map(\.reference))).sorted(by: referenceLess)
                ))
            case .missing:
                continue
            case .symbolicLink, .realFile, .directory, .unavailable:
                conflicts.append(LegacyMountConflict(
                    linkPath: legacyLink.path,
                    skillIDs: group.map(\.reference.skillID).sorted(),
                    reason: .legacyObjectChanged
                ))
            }
        }

        let linkNames = managedChanges.map(\.linkName).sorted()
        let candidateReaderImpact = readerImpact(
            oldAssessment: oldReaderAssessment,
            newAssessment: newReaderAssessment,
            affectedLinkNames: linkNames
        )
        var creates: [LegacyMountLinkChange] = []
        var removes: [LegacyMountLinkChange] = []
        var satisfied: [LegacyMountLinkChange] = []
        var preserved: [LegacyMountPreservation] = []

        for change in managedChanges.sorted(by: changeLess) {
            let officialURL = URL(fileURLWithPath: change.officialLinkPath)
            let officialObservation = ProjectBindingDiskSnapshot.inspectObject(
                at: officialURL,
                fileManager: fileManager
            )
            switch phase {
            case .createOfficialLinks:
                guard releaseGateSatisfied else {
                    preserved.append(LegacyMountPreservation(
                        linkPath: change.legacyLinkPath,
                        reason: .releaseGateBlocked
                    ))
                    continue
                }
                switch officialObservation {
                case .missing:
                    creates.append(change)
                case let .symbolicLink(rawTargetPath)
                    where rawTargetPath == change.canonicalTargetPath:
                    satisfied.append(change)
                case .symbolicLink, .realFile, .directory, .unavailable:
                    conflicts.append(LegacyMountConflict(
                        linkPath: change.officialLinkPath,
                        skillIDs: change.references.map(\.skillID).sorted(),
                        reason: .officialObjectConflict
                    ))
                }
            case .cleanupLegacyLinks:
                guard !LibraryBackLinks.isBackLink(URL(fileURLWithPath: change.legacyLinkPath)) else {
                    preserved.append(LegacyMountPreservation(linkPath: change.legacyLinkPath, reason: .importBackLink))
                    continue
                }
                guard releaseGateSatisfied else {
                    preserved.append(LegacyMountPreservation(
                        linkPath: change.legacyLinkPath,
                        reason: .releaseGateBlocked
                    ))
                    continue
                }
                guard candidateReaderImpact.cleanupAuthorized else {
                    preserved.append(LegacyMountPreservation(
                        linkPath: change.legacyLinkPath,
                        reason: .unknownReaderImpact(
                            migrationUnknownReason(candidateReaderImpact)
                        )
                    ))
                    continue
                }
                guard case let .symbolicLink(rawTargetPath) = officialObservation,
                      rawTargetPath == change.canonicalTargetPath else {
                    preserved.append(LegacyMountPreservation(
                        linkPath: change.legacyLinkPath,
                        reason: .officialLinkNotReady
                    ))
                    continue
                }
                if hasLegacyDestinationReference(
                    linkName: change.linkName,
                    collections: collections,
                    skills: skills,
                    legacyDestination: legacyDestination,
                    importedPaths: importedPaths
                ) {
                    preserved.append(LegacyMountPreservation(
                        linkPath: change.legacyLinkPath,
                        reason: .referencedAtLegacyDestination
                    ))
                    continue
                }
                removes.append(change)
            }
        }

        let affectedReaderLinkNames: [String]
        switch phase {
        case .createOfficialLinks:
            affectedReaderLinkNames = creates.map(\.linkName).sorted()
        case .cleanupLegacyLinks:
            affectedReaderLinkNames = candidateReaderImpact.cleanupAuthorized
                ? removes.map(\.linkName).sorted()
                : linkNames
        }
        let displayedReaderImpact = readerImpact(
            oldAssessment: oldReaderAssessment,
            newAssessment: newReaderAssessment,
            affectedLinkNames: affectedReaderLinkNames
        )

        return LegacyMountMigrationChangeSet(
            phase: phase,
            releaseGateSatisfied: releaseGateSatisfied,
            legacyDestinationPath: legacyDestination.path,
            officialDestinationPath: officialDestination.path,
            linksToCreate: creates.sorted(by: changeLess),
            legacyLinksToRemove: removes.sorted(by: changeLess),
            alreadySatisfied: satisfied.sorted(by: changeLess),
            conflicts: conflicts.sorted(by: conflictLess),
            preservedLegacyLinks: preserved.sorted { $0.linkPath < $1.linkPath },
            readerImpact: displayedReaderImpact
        )
    }

    @MainActor
    static func execute(
        _ preview: LegacyMountMigrationChangeSet,
        modelContext: ModelContext,
        skills: @escaping () -> [Skill],
        compatibility: ProjectBindingCompatibility,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        canonicalLibraryURL: URL = AgentRegistry.canonicalGlobalSkillsDir,
        importedPaths: [String: String] = AgentRegistry.storedImportedAgentFolders(),
        installedReaderVersion: InstalledReaderVersion? = nil,
        releaseGateOverride: Bool? = nil,
        fileManager: FileManager = .default,
        hooks: LegacyMountMigrationHooks = LegacyMountMigrationHooks()
    ) -> LegacyMountMigrationReport {
        var report = LegacyMountMigrationReport()
        let operations = preview.phase == .createOfficialLinks
            ? preview.linksToCreate
            : preview.legacyLinksToRemove
        for operation in operations {
            let operationPath = preview.phase == .createOfficialLinks
                ? operation.officialLinkPath
                : operation.legacyLinkPath
            let fresh: LegacyMountMigrationChangeSet
            do {
                fresh = try self.preview(
                    phase: preview.phase,
                    modelContext: modelContext,
                    skills: skills(),
                    compatibility: compatibility,
                    homeURL: homeURL,
                    canonicalLibraryURL: canonicalLibraryURL,
                    importedPaths: importedPaths,
                    installedReaderVersion: installedReaderVersion,
                    releaseGateOverride: releaseGateOverride,
                    fileManager: fileManager
                )
            } catch {
                report.skipped.append(.init(
                    linkPath: operationPath,
                    reason: .revalidationFailed(error.localizedDescription)
                ))
                continue
            }
            do {
                switch preview.phase {
                case .createOfficialLinks:
                    if fresh.alreadySatisfied.contains(operation) {
                        report.alreadySatisfied.append(operation.officialLinkPath)
                        continue
                    }
                    guard fresh.linksToCreate.contains(operation) else {
                        report.skipped.append(.init(
                            linkPath: operation.officialLinkPath,
                            reason: .stalePreview
                        ))
                        continue
                    }
                    try hooks.beforeMutation(operation)
                    let officialURL = URL(fileURLWithPath: operation.officialLinkPath)
                    try fileManager.createDirectory(
                        at: officialURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    guard ProjectBindingDiskSnapshot.inspectObject(
                        at: officialURL,
                        fileManager: fileManager
                    ) == .missing else {
                        report.skipped.append(.init(
                            linkPath: operation.officialLinkPath,
                            reason: .stalePreview
                        ))
                        continue
                    }
                    try fileManager.createSymbolicLink(
                        atPath: operation.officialLinkPath,
                        withDestinationPath: operation.canonicalTargetPath
                    )
                    do {
                        try hooks.afterCreate(operation)
                        guard ProjectBindingDiskSnapshot.inspectObject(
                            at: officialURL,
                            fileManager: fileManager
                        ) == .symbolicLink(rawTargetPath: operation.canonicalTargetPath) else {
                            throw LegacyMountMigrationExecutionError.postconditionFailed
                        }
                        report.changed.append(operation.officialLinkPath)
                    } catch {
                        if ProjectBindingDiskSnapshot.inspectObject(
                            at: officialURL,
                            fileManager: fileManager
                        ) == .symbolicLink(rawTargetPath: operation.canonicalTargetPath) {
                            do {
                                try removeExactSymlink(
                                    at: officialURL,
                                    rawTargetPath: operation.canonicalTargetPath
                                )
                                report.compensated.append(operation.officialLinkPath)
                            } catch {
                                report.rollbackFailures.append(operation.officialLinkPath)
                            }
                        } else {
                            report.rollbackFailures.append(operation.officialLinkPath)
                        }
                        report.skipped.append(.init(
                            linkPath: operation.officialLinkPath,
                            reason: .postconditionFailed
                        ))
                    }
                case .cleanupLegacyLinks:
                    let legacyURL = URL(fileURLWithPath: operation.legacyLinkPath)
                    if ProjectBindingDiskSnapshot.inspectObject(
                        at: legacyURL,
                        fileManager: fileManager
                    ) == .missing,
                       ProjectBindingDiskSnapshot.inspectObject(
                           at: URL(fileURLWithPath: operation.officialLinkPath),
                           fileManager: fileManager
                       ) == .symbolicLink(rawTargetPath: operation.canonicalTargetPath) {
                        report.alreadySatisfied.append(operation.legacyLinkPath)
                        continue
                    }
                    guard fresh.legacyLinksToRemove.contains(operation) else {
                        report.skipped.append(.init(
                            linkPath: operation.legacyLinkPath,
                            reason: fresh.readerImpact.cleanupAuthorized
                                ? .stalePreview
                                : .readerImpactUnknown
                        ))
                        continue
                    }
                    let officialURL = URL(fileURLWithPath: operation.officialLinkPath)
                    guard ProjectBindingDiskSnapshot.inspectObject(
                        at: officialURL,
                        fileManager: fileManager
                    ) == .symbolicLink(rawTargetPath: operation.canonicalTargetPath) else {
                        report.skipped.append(.init(
                            linkPath: operation.legacyLinkPath,
                            reason: .stalePreview
                        ))
                        continue
                    }
                    guard ProjectBindingDiskSnapshot.inspectObject(
                        at: legacyURL,
                        fileManager: fileManager
                    ) == .symbolicLink(
                        rawTargetPath: operation.expectedLegacyRawTargetPath
                    ) else {
                        report.skipped.append(.init(
                            linkPath: operation.legacyLinkPath,
                            reason: .stalePreview
                        ))
                        continue
                    }
                    try hooks.beforeMutation(operation)
                    try removeExactSymlink(
                        at: legacyURL,
                        rawTargetPath: operation.expectedLegacyRawTargetPath
                    )
                    report.changed.append(operation.legacyLinkPath)
                }
            } catch {
                report.skipped.append(.init(
                    linkPath: operationPath,
                    reason: .executionFailed(error.localizedDescription)
                ))
            }
        }
        report.changed.sort()
        report.alreadySatisfied.sort()
        report.compensated.sort()
        report.rollbackFailures.sort()
        return report
    }

    private static func readerImpact(
        oldAssessment: MigrationReaderSetAssessment,
        newAssessment: MigrationReaderSetAssessment,
        affectedLinkNames: [String]
    ) -> LegacyReaderImpact {
        var oldEvidence: [GlobalSkillReaderDefinition: String] = [:]
        var newEvidence: [GlobalSkillReaderDefinition: String] = [:]
        var unknownEvidence: [GlobalSkillReaderDefinition: String] = [:]

        func collect(
            _ assessment: MigrationReaderSetAssessment,
            established: inout [GlobalSkillReaderDefinition: String]
        ) {
            for (reader, evidence) in assessment.evidenceByReader {
                switch evidence {
                case let .established(summary):
                    established[reader] = summary
                case .absent:
                    break
                case let .unknown(reason):
                    unknownEvidence[reader] = reason
                }
            }
            if let reason = assessment.inventoryError {
                unknownEvidence[GlobalSkillReaderDefinition(
                    id: "unverified-inventory-\(assessment.destinationID)",
                    displayName: String(localized: "Unverified Reader inventory")
                )] = reason
            }
        }
        collect(oldAssessment, established: &oldEvidence)
        collect(newAssessment, established: &newEvidence)

        let unknownReaders = Set(unknownEvidence.keys)
        let oldReaders = Set(oldEvidence.keys).subtracting(unknownReaders)
        let newReaders = Set(newEvidence.keys).subtracting(unknownReaders)

        func entries(
            _ readers: Set<GlobalSkillReaderDefinition>,
            summaries: [GlobalSkillReaderDefinition: String]
        ) -> [LegacyReaderImpactEntry] {
            readers.sorted { $0.displayName < $1.displayName }.map {
                LegacyReaderImpactEntry(
                    reader: $0,
                    affectedLinkNames: affectedLinkNames,
                    evidenceSummary: summaries[$0] ?? String(localized: "Reader evidence is incomplete.")
                )
            }
        }

        var duplicateEvidence = oldEvidence
        for (reader, summary) in newEvidence {
            if let oldSummary = duplicateEvidence[reader], oldSummary != summary {
                duplicateEvidence[reader] = "Old: \(oldSummary); new: \(summary)"
            } else {
                duplicateEvidence[reader] = summary
            }
        }

        return LegacyReaderImpact(
            willBecomeDiscoverableBy: entries(
                newReaders.subtracting(oldReaders),
                summaries: newEvidence
            ),
            mayStopBeingDiscoverableBy: entries(
                oldReaders.subtracting(newReaders),
                summaries: oldEvidence
            ),
            mayCreateDuplicateDiscoveryIn: entries(
                oldReaders.intersection(newReaders),
                summaries: duplicateEvidence
            ),
            unknown: entries(unknownReaders, summaries: unknownEvidence),
            cleanupAuthorized: oldAssessment.cleanupEvidenceComplete
                && newAssessment.cleanupEvidenceComplete
        )
    }

    private static func migrationUnknownReason(_ impact: LegacyReaderImpact) -> String {
        let reasons = impact.unknown.map(\.evidenceSummary)
        return reasons.isEmpty
            ? String(localized: "Reader impact is not fully established.")
            : reasons.joined(separator: "; ")
    }

    private static func hasLegacyDestinationReference(
        linkName: String,
        collections: [LegacyMountCollectionSnapshot],
        skills: [Skill],
        legacyDestination: URL,
        importedPaths: [String: String]
    ) -> Bool {
        let physicalLegacy = legacyDestination.resolvingSymlinksInPath().standardizedFileURL.path
        for collection in collections {
            for agentID in collection.mountedAgentIDs {
                guard let agent = AgentRegistry.agent(id: agentID),
                      AgentRegistry.resolvedSkillsDir(
                          for: agent,
                          importedPaths: importedPaths
                      ).resolvingSymlinksInPath().standardizedFileURL.path == physicalLegacy
                else { continue }
                let resolution = CollectionSupport.resolveMemberIDs(
                    collection.memberSkillIDs,
                    skills: skills
                )
                if resolution.members.contains(where: {
                    SymlinkInstaller.sanitize($0.name) == linkName
                }) {
                    return true
                }
            }
        }
        return false
    }

    /// Re-check and unlink through an opened parent directory so a path replacement
    /// between preview and mutation cannot cause a different object to be removed.
    private static func removeExactSymlink(
        at linkURL: URL,
        rawTargetPath: String
    ) throws {
        let standardized = linkURL.standardizedFileURL
        let parentPath = standardized.deletingLastPathComponent().path
        let linkName = standardized.lastPathComponent
        guard linkName != ".", linkName != "..",
              !linkName.contains("/"), !linkName.contains("\0") else {
            throw LegacyMountMigrationExecutionError.filesystemChanged(standardized.path)
        }
        let directoryFD = Darwin.open(
            parentPath,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard directoryFD >= 0 else {
            throw LegacyMountMigrationExecutionError.filesystemChanged(parentPath)
        }
        defer { Darwin.close(directoryFD) }

        var descriptorInfo = stat()
        var pathInfo = stat()
        guard Darwin.fstat(directoryFD, &descriptorInfo) == 0,
              Darwin.lstat(parentPath, &pathInfo) == 0,
              descriptorInfo.st_mode & S_IFMT == S_IFDIR,
              pathInfo.st_mode & S_IFMT == S_IFDIR,
              descriptorInfo.st_dev == pathInfo.st_dev,
              descriptorInfo.st_ino == pathInfo.st_ino else {
            throw LegacyMountMigrationExecutionError.filesystemChanged(parentPath)
        }

        var linkInfo = stat()
        let statResult = linkName.withCString { pointer in
            Darwin.fstatat(directoryFD, pointer, &linkInfo, AT_SYMLINK_NOFOLLOW)
        }
        guard statResult == 0, linkInfo.st_mode & S_IFMT == S_IFLNK else {
            throw LegacyMountMigrationExecutionError.filesystemChanged(standardized.path)
        }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) * 4)
        let count = linkName.withCString { pointer in
            Darwin.readlinkat(directoryFD, pointer, &buffer, buffer.count)
        }
        guard count >= 0, count < buffer.count,
              String(decoding: buffer.prefix(count).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                == rawTargetPath else {
            throw LegacyMountMigrationExecutionError.filesystemChanged(standardized.path)
        }
        let unlinkResult = linkName.withCString { pointer in
            Darwin.unlinkat(directoryFD, pointer, 0)
        }
        guard unlinkResult == 0 else {
            throw LegacyMountMigrationExecutionError.filesystemChanged(standardized.path)
        }
        var postInfo = stat()
        let postResult = linkName.withCString { pointer in
            Darwin.fstatat(directoryFD, pointer, &postInfo, AT_SYMLINK_NOFOLLOW)
        }
        guard postResult != 0, errno == ENOENT else {
            throw LegacyMountMigrationExecutionError.postconditionFailed
        }
    }

    private static func isInside(_ url: URL, root: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    private static func referenceLess(
        _ lhs: LegacyMountIntentReference,
        _ rhs: LegacyMountIntentReference
    ) -> Bool {
        if lhs.collectionID != rhs.collectionID {
            return lhs.collectionID.uuidString < rhs.collectionID.uuidString
        }
        if lhs.agentID != rhs.agentID { return lhs.agentID < rhs.agentID }
        return lhs.skillID < rhs.skillID
    }

    private static func changeLess(
        _ lhs: LegacyMountLinkChange,
        _ rhs: LegacyMountLinkChange
    ) -> Bool {
        lhs.linkName < rhs.linkName
    }

    private static func conflictLess(
        _ lhs: LegacyMountConflict,
        _ rhs: LegacyMountConflict
    ) -> Bool {
        (lhs.linkPath ?? "") < (rhs.linkPath ?? "")
    }
}

private struct LegacyCandidate {
    let linkName: String
    let canonicalTargetURL: URL
    let reference: LegacyMountIntentReference
}

private enum LegacyMountMigrationExecutionError: Error, LocalizedError {
    case filesystemChanged(String)
    case postconditionFailed

    var errorDescription: String? {
        switch self {
        case let .filesystemChanged(path):
            String(localized: "The filesystem changed before the exact migration operation at \(path).")
        case .postconditionFailed:
            String(localized: "The migration filesystem postcondition could not be verified.")
        }
    }
}
