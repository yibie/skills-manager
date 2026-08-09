import Foundation
import Testing
@testable import SkillsManager

struct ProjectBindingChangeSetTests {
    private let fixture = ProjectBindingTestFixture()

    private func oneLinkGraph(
        projectID: UUID,
        bindingIDs: [UUID],
        skillName: String = "Deploy",
        caseSensitive: Bool = true
    ) throws -> (ExpectedProjectGraph, Skill) {
        let skill = fixture.skill(name: skillName, sourceLeaf: "source-\(projectID.uuidString)")
        let collections = bindingIDs.enumerated().map { index, bindingID in
            fixture.collection(id: fixture.uuid(100 + index), skills: [skill])
        }
        let bindings = zip(bindingIDs, collections).map { bindingID, collection in
            fixture.binding(
                id: bindingID,
                projectID: projectID,
                collectionID: collection.id
            )
        }
        let graph = fixture.graph(
            projects: [fixture.project(id: projectID, caseSensitive: caseSensitive)],
            bindings: bindings,
            collections: collections,
            skills: [skill]
        )
        _ = try #require(graph.links.first)
        return (graph, skill)
    }

    private func ledger(
        for link: ExpectedProjectLink,
        id: UUID,
        rawTargetPath: String? = nil,
        cleanupState: String = ManagedProjectLinkCleanupState.active.rawValue
    ) -> ManagedProjectLinkSnapshot {
        ManagedProjectLinkSnapshot(
            id: id,
            projectID: link.key.projectID,
            destinationID: link.destinationIDs[0],
            skillID: link.skillIDs[0],
            linkPath: link.linkURL.path,
            lastWrittenTargetPath: rawTargetPath ?? link.canonicalSourceURL.path,
            cleanupState: cleanupState
        )
    }

    @Test
    func removingOneSharedReferenceKeepsTheLinkAndLastReferencePlansSafeRemoval() throws {
        let projectID = fixture.uuid(200)
        let remainingBinding = fixture.uuid(201)
        let (sharedGraph, _) = try oneLinkGraph(
            projectID: projectID,
            bindingIDs: [remainingBinding, fixture.uuid(202)]
        )
        let link = try #require(sharedGraph.links.first)
        let record = ledger(for: link, id: fixture.uuid(203))
        let disk = fixture.disk(
            for: sharedGraph,
            object: .symbolicLink(rawTargetPath: record.lastWrittenTargetPath)
        )

        let afterOneReferenceRemoved = ExpectedProjectGraph(
            links: [ExpectedProjectLink(
                key: link.key,
                projectRootURL: link.projectRootURL,
                linkURL: link.linkURL,
                canonicalSourceURL: link.canonicalSourceURL,
                bindingIDs: [remainingBinding],
                destinationIDs: link.destinationIDs,
                skillIDs: link.skillIDs,
                volumeSupportsCaseSensitiveNames: link.volumeSupportsCaseSensitiveNames
            )],
            conflicts: [],
            unavailableProjects: []
        )
        let keep = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: afterOneReferenceRemoved,
            disk: disk,
            managedLinks: [record]
        ))
        #expect(keep.linksToCreate.isEmpty)
        #expect(keep.linksToRemove.isEmpty)
        #expect(keep.linksToRetarget.isEmpty)
        #expect(keep.conflicts.isEmpty)
        #expect(keep.unresolvedOwnedLinks.isEmpty)

        let remove = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: ExpectedProjectGraph(links: [], conflicts: [], unavailableProjects: []),
            disk: disk,
            managedLinks: [record]
        ))
        #expect(remove.linksToRemove.count == 1)
        #expect(remove.linksToRemove[0].ledgerID == record.id)
        #expect(remove.linksToRemove[0].observedRawTargetPath == record.lastWrittenTargetPath)
        #expect(!remove.linksToRemove[0].linkWasMissing)
    }

    @Test
    func missingExpectedLinkCreatesWithoutWritingAndPlanningIsDeterministic() throws {
        let (graph, _) = try oneLinkGraph(
            projectID: fixture.uuid(210),
            bindingIDs: [fixture.uuid(211)]
        )
        let link = try #require(graph.links.first)
        let disk = fixture.disk(
            for: graph,
            object: .missing,
            destinationState: .missing
        )
        let input = ProjectBindingPlannerInput(graph: graph, disk: disk, managedLinks: [])

        let first = ProjectBindingService.plan(input)
        let second = ProjectBindingService.plan(input)

        #expect(first == second)
        #expect(first.linksToCreate.count == 1)
        #expect(first.linksToCreate[0].linkPath == link.linkURL.path)
        #expect(first.linksToCreate[0].targetPath == link.canonicalSourceURL.path)
        #expect(!FileManager.default.fileExists(atPath: link.linkURL.path))
    }

    @Test
    func ownedLinkRetargetsOnlyWhenRawTargetStillMatchesTheLedger() throws {
        let (graph, _) = try oneLinkGraph(
            projectID: fixture.uuid(220),
            bindingIDs: [fixture.uuid(221)]
        )
        let link = try #require(graph.links.first)
        let oldTarget = fixture.root.appendingPathComponent("old-library/deploy").path
        let record = ledger(for: link, id: fixture.uuid(222), rawTargetPath: oldTarget)
        let unchangedDisk = fixture.disk(
            for: graph,
            object: .symbolicLink(rawTargetPath: oldTarget)
        )

        let retarget = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: unchangedDisk,
            managedLinks: [record]
        ))
        #expect(retarget.linksToRetarget.count == 1)
        #expect(retarget.linksToRetarget[0].oldRawTargetPath == oldTarget)
        #expect(retarget.linksToRetarget[0].newTargetPath == link.canonicalSourceURL.path)

        let externallyChanged = fixture.disk(
            for: graph,
            object: .symbolicLink(rawTargetPath: "/external/target")
        )
        let refuse = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: externallyChanged,
            managedLinks: [record]
        ))
        #expect(refuse.linksToRetarget.isEmpty)
        #expect(refuse.unresolvedOwnedLinks.count == 1)
        #expect(refuse.unresolvedOwnedLinks[0].reason == .changedExternally)
    }

    @Test
    func unownedCanonicalWrongSourceAndRealObjectsAreDistinctConflicts() throws {
        let (graph, _) = try oneLinkGraph(
            projectID: fixture.uuid(230),
            bindingIDs: [fixture.uuid(231)]
        )
        let link = try #require(graph.links.first)

        let canonical = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: fixture.disk(
                for: graph,
                object: .symbolicLink(rawTargetPath: link.canonicalSourceURL.path)
            ),
            managedLinks: []
        ))
        #expect(canonical.conflicts.count == 1)
        #expect(canonical.conflicts[0].kind == .unownedCanonicalLink)

        let wrong = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: fixture.disk(for: graph, object: .symbolicLink(rawTargetPath: "/wrong/source")),
            managedLinks: []
        ))
        #expect(wrong.conflicts.count == 1)
        #expect(wrong.conflicts[0].kind == .wrongSourceSymlink(rawTargetPath: "/wrong/source"))

        let real = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: fixture.disk(for: graph, object: .realFile),
            managedLinks: []
        ))
        #expect(real.conflicts.count == 1)
        #expect(real.conflicts[0].kind == .realObject)
    }

    @Test
    func staleOwnedLinksDeleteOnlyWithExactRawOwnershipEvidence() throws {
        let (graph, _) = try oneLinkGraph(
            projectID: fixture.uuid(240),
            bindingIDs: [fixture.uuid(241)]
        )
        let link = try #require(graph.links.first)
        let record = ledger(for: link, id: fixture.uuid(242))
        let emptyGraph = ExpectedProjectGraph(links: [], conflicts: [], unavailableProjects: [])

        let missingDisk = ProjectBindingDiskSnapshot(
            canonicalSources: [:],
            destinations: [:],
            exactObjects: [link.linkURL.path: .missing]
        )
        let clearMissing = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: emptyGraph,
            disk: missingDisk,
            managedLinks: [record]
        ))
        #expect(clearMissing.linksToRemove.count == 1)
        #expect(clearMissing.linksToRemove[0].linkWasMissing)

        let changedDisk = ProjectBindingDiskSnapshot(
            canonicalSources: [:],
            destinations: [:],
            exactObjects: [link.linkURL.path: .symbolicLink(rawTargetPath: "/changed")]
        )
        let refuseChanged = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: emptyGraph,
            disk: changedDisk,
            managedLinks: [record]
        ))
        #expect(refuseChanged.linksToRemove.isEmpty)
        #expect(refuseChanged.unresolvedOwnedLinks[0].reason == .changedExternally)
    }

    @Test
    func sourceDestinationAndActualDirectoryFailuresAreTyped() throws {
        let (graph, _) = try oneLinkGraph(
            projectID: fixture.uuid(250),
            bindingIDs: [fixture.uuid(251)],
            caseSensitive: true
        )
        let link = try #require(graph.links.first)

        let missingSource = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: fixture.disk(for: graph, object: .missing, source: .missing),
            managedLinks: []
        ))
        #expect(missingSource.linksToCreate.isEmpty)
        #expect(missingSource.conflicts[0].kind == .canonicalSourceMissing(link.canonicalSourceURL.path))

        let notDirectory = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: fixture.disk(for: graph, object: .missing, destinationState: .notDirectory),
            managedLinks: []
        ))
        #expect(notDirectory.conflicts[0].kind == .destinationIsNotDirectory)

        let duplicateEntries = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: fixture.disk(
                for: graph,
                object: .missing,
                destinationState: .available(entries: [
                    .init(name: link.key.linkName, object: .missing),
                    .init(name: link.key.linkName, object: .missing),
                ])
            ),
            managedLinks: []
        ))
        #expect(
            duplicateEntries.conflicts[0].kind
                == .directoryNameCollision([link.key.linkName, link.key.linkName])
        )

        let uppercaseNeighbor = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: fixture.disk(
                for: graph,
                object: .missing,
                destinationState: .available(entries: [
                    .init(name: "DEPLOY", object: .realFile),
                ])
            ),
            managedLinks: []
        ))
        #expect(uppercaseNeighbor.conflicts.isEmpty)
        #expect(uppercaseNeighbor.linksToCreate.count == 1)

        let (caseInsensitiveGraph, _) = try oneLinkGraph(
            projectID: fixture.uuid(252),
            bindingIDs: [fixture.uuid(253)],
            caseSensitive: false
        )
        let caseInsensitiveLink = try #require(caseInsensitiveGraph.links.first)
        let caseInsensitiveDisk = ProjectBindingDiskSnapshot(
            canonicalSources: [caseInsensitiveLink.canonicalSourceURL.path: .available],
            destinations: [
                caseInsensitiveLink.key.physicalDestinationPath: ProjectDestinationDiskSnapshot(
                    projectID: caseInsensitiveLink.key.projectID,
                    physicalPath: caseInsensitiveLink.key.physicalDestinationPath,
                    volumeSupportsCaseSensitiveNames: false,
                    state: .available(entries: [
                        .init(name: "DEPLOY", object: .realFile),
                    ])
                ),
            ],
            // On a case-insensitive volume, lstat("deploy") observes the existing "DEPLOY".
            exactObjects: [caseInsensitiveLink.linkURL.path: .realFile]
        )
        let caseInsensitiveNeighbor = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: caseInsensitiveGraph,
            disk: caseInsensitiveDisk,
            managedLinks: []
        ))
        #expect(caseInsensitiveNeighbor.linksToCreate.isEmpty)
        #expect(caseInsensitiveNeighbor.conflicts[0].kind == .realObject)
    }

    @Test
    func incompleteOrUnavailableProjectsNeverPlanStaleLedgerDeletion() throws {
        let projectID = fixture.uuid(255)
        let (completeGraph, _) = try oneLinkGraph(
            projectID: projectID,
            bindingIDs: [fixture.uuid(256)]
        )
        let link = try #require(completeGraph.links.first)
        let record = ledger(for: link, id: fixture.uuid(257))
        let disk = fixture.disk(
            for: completeGraph,
            object: .symbolicLink(rawTargetPath: record.lastWrittenTargetPath),
            source: .missing
        )

        let sourceMissing = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: completeGraph,
            disk: disk,
            managedLinks: [record]
        ))
        #expect(sourceMissing.linksToRemove.isEmpty)
        #expect(sourceMissing.conflicts.count == 1)

        let unavailable = ExpectedProjectGraph(
            links: [],
            conflicts: [],
            unavailableProjects: [ProjectBindingUnavailableProject(
                projectID: projectID,
                bindingIDs: [fixture.uuid(256)],
                reason: .validationFailed(.accessDenied)
            )]
        )
        let unavailableResult = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: unavailable,
            disk: disk,
            managedLinks: [record]
        ))
        #expect(unavailableResult.linksToRemove.isEmpty)
        #expect(
            unavailableResult.unresolvedOwnedLinks[0].reason
                == .projectUnavailable(.validationFailed(.accessDenied))
        )

        let incomplete = ExpectedProjectGraph(
            links: [],
            conflicts: [ProjectBindingConflict(
                projectID: projectID,
                bindingIDs: [fixture.uuid(256)],
                destinationIDs: [fixture.destination.id],
                skillIDs: [],
                linkPath: nil,
                kind: .missingCollection(fixture.uuid(258))
            )],
            unavailableProjects: []
        )
        let incompleteResult = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: incomplete,
            disk: disk,
            managedLinks: [record]
        ))
        #expect(incompleteResult.linksToRemove.isEmpty)
        #expect(incompleteResult.unresolvedOwnedLinks[0].reason == .incompleteExpectedGraph)
    }

    @Test
    func newlyConflictingBindingNeverDeletesThePreviouslyManagedLink() throws {
        let projectID = fixture.uuid(264)
        let firstBinding = fixture.uuid(265)
        let secondBinding = fixture.uuid(266)
        let (previousGraph, _) = try oneLinkGraph(
            projectID: projectID,
            bindingIDs: [firstBinding]
        )
        let link = try #require(previousGraph.links.first)
        let record = ledger(for: link, id: fixture.uuid(267))
        let disk = fixture.disk(
            for: previousGraph,
            object: .symbolicLink(rawTargetPath: record.lastWrittenTargetPath)
        )
        let conflicted = ExpectedProjectGraph(
            links: [],
            conflicts: [ProjectBindingConflict(
                projectID: projectID,
                bindingIDs: [firstBinding, secondBinding],
                destinationIDs: link.destinationIDs,
                skillIDs: link.skillIDs + ["path:/different/source"],
                linkPath: link.linkURL.path,
                kind: .differentCanonicalSources([
                    link.canonicalSourceURL.path,
                    "/different/source",
                ])
            )],
            unavailableProjects: []
        )

        let result = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: conflicted,
            disk: disk,
            managedLinks: [record]
        ))

        #expect(result.linksToRemove.isEmpty)
        #expect(result.conflicts == conflicted.conflicts)
        #expect(result.unresolvedOwnedLinks.count == 1)
        #expect(result.unresolvedOwnedLinks[0].reason == .conflictedExpectedGraph)
    }

    @Test
    func unresolvedLedgerDebtAndDuplicateRowsNeverBecomeDeleteOperations() throws {
        let (graph, _) = try oneLinkGraph(
            projectID: fixture.uuid(260),
            bindingIDs: [fixture.uuid(261)]
        )
        let link = try #require(graph.links.first)
        let debt = ledger(
            for: link,
            id: fixture.uuid(262),
            cleanupState: ManagedProjectLinkCleanupState.unresolved.rawValue
        )
        let duplicate = ledger(for: link, id: fixture.uuid(263))
        let disk = fixture.disk(
            for: graph,
            object: .symbolicLink(rawTargetPath: link.canonicalSourceURL.path)
        )

        let duplicateResult = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: disk,
            managedLinks: [debt, duplicate]
        ))
        #expect(duplicateResult.linksToRemove.isEmpty)
        #expect(duplicateResult.linksToRetarget.isEmpty)
        #expect(duplicateResult.unresolvedOwnedLinks.count == 2)
        for unresolved in duplicateResult.unresolvedOwnedLinks {
            guard case let .duplicateLedgerRecords(ids) = unresolved.reason else {
                Issue.record("Expected duplicate-ledger refusal")
                continue
            }
            #expect(ids == [debt.id, duplicate.id])
        }

        let debtOnly = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: disk,
            managedLinks: [debt]
        ))
        #expect(debtOnly.linksToRemove.isEmpty)
        #expect(debtOnly.unresolvedOwnedLinks[0].reason == .cleanupDebt)
    }

    @Test
    func readerOutcomesRemainSeparateFromPhysicalOperations() throws {
        let (graph, _) = try oneLinkGraph(
            projectID: fixture.uuid(270),
            bindingIDs: [fixture.uuid(271)]
        )
        let link = try #require(graph.links.first)
        let outcome = ProjectBindingReaderOutcome(
            key: link.key,
            bindingIDs: link.bindingIDs,
            destinationID: fixture.destination.id,
            surfaceID: "test-reader",
            diagnostics: [ReaderDiagnostic(
                readerID: "test",
                surfaceID: "test-reader",
                kind: .invocationSelectionUnverified(scope: .user),
                severity: .actionRequired,
                relatedPath: nil
            )]
        )
        let result = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: fixture.disk(for: graph, object: .missing),
            managedLinks: [],
            readerOutcomes: [outcome]
        ))

        #expect(result.linksToCreate.count == 1)
        #expect(result.conflicts.isEmpty)
        #expect(result.readerOutcomes == [outcome])
    }

    @Test
    func diskCaptureUsesLstatAndPreservesDanglingRawSymlinkTargets() throws {
        let temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("project-binding-observation-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let projectRoot = temporaryRoot.appendingPathComponent("project")
        let destinationRoot = projectRoot.appendingPathComponent(".agents/skills")
        let canonicalSource = temporaryRoot.appendingPathComponent("library/deploy")
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: canonicalSource, withIntermediateDirectories: true)
        try "# Deploy".write(
            to: canonicalSource.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        let skill = Skill(
            id: "local:observation",
            name: "Deploy",
            displayName: "Deploy",
            baseDescription: "",
            baseDescriptionLocale: "en",
            localizedDescription: nil,
            source: .local,
            version: nil,
            filePath: canonicalSource.appendingPathComponent("SKILL.md"),
            directoryPath: canonicalSource,
            canonicalPath: canonicalSource,
            compatibleAgents: [],
            tags: [],
            markdownContent: "",
            frontmatter: [:]
        )
        let projectID = fixture.uuid(280)
        let collectionID = fixture.uuid(281)
        let bindingID = fixture.uuid(282)
        let snapshot = BoundProjectSnapshot(
            locatorPath: projectRoot.path,
            resolvedPath: projectRoot.path,
            volumeIdentifier: "volume",
            fileResourceIdentifier: "file",
            volumeSupportsCaseSensitiveNames: true,
            gitTopology: nil
        )
        let graph = fixture.graph(
            projects: [ProjectBindingProjectSnapshot(
                id: projectID,
                locatorPath: projectRoot.path,
                availability: .available(snapshot)
            )],
            bindings: [fixture.binding(
                id: bindingID,
                projectID: projectID,
                collectionID: collectionID
            )],
            collections: [fixture.collection(id: collectionID, skills: [skill])],
            skills: [skill]
        )
        let link = try #require(graph.links.first)
        let rawTarget = "../../missing-target"
        try FileManager.default.createSymbolicLink(
            atPath: link.linkURL.path,
            withDestinationPath: rawTarget
        )

        let dangling = ProjectBindingDiskSnapshot.capture(graph: graph, managedLinks: [])
        #expect(dangling.canonicalSources[canonicalSource.path] == .available)
        #expect(
            dangling.exactObjects[link.linkURL.path]
                == .symbolicLink(rawTargetPath: rawTarget)
        )
        let danglingPlan = ProjectBindingService.plan(ProjectBindingPlannerInput(
            graph: graph,
            disk: dangling,
            managedLinks: []
        ))
        #expect(
            danglingPlan.conflicts[0].kind
                == .wrongSourceSymlink(rawTargetPath: rawTarget)
        )

        try FileManager.default.removeItem(at: link.linkURL)
        try "occupied".write(to: link.linkURL, atomically: true, encoding: .utf8)
        let occupied = ProjectBindingDiskSnapshot.capture(graph: graph, managedLinks: [])
        #expect(occupied.exactObjects[link.linkURL.path] == .realFile)
    }
}
