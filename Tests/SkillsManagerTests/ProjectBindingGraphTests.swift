import Foundation
import Testing
@testable import SkillsManager

struct ProjectBindingTestFixture {
    let root = URL(fileURLWithPath: "/tmp/project-binding-planner")
    let compatibility = try! ProjectBindingCompatibility.loadBundled()
    let destination = AgentRegistry.skillDestinations.first {
        $0.id == "agents-project-skills"
    }!

    func uuid(_ suffix: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", suffix))!
    }

    func project(
        id: UUID,
        name: String = "project",
        caseSensitive: Bool = true,
        availability: ProjectBindingProjectAvailability? = nil
    ) -> ProjectBindingProjectSnapshot {
        let path = root.appendingPathComponent(name).path
        let snapshot = BoundProjectSnapshot(
            locatorPath: path,
            resolvedPath: path,
            volumeIdentifier: "volume",
            fileResourceIdentifier: "file-\(id.uuidString)",
            volumeSupportsCaseSensitiveNames: caseSensitive,
            gitTopology: nil
        )
        return ProjectBindingProjectSnapshot(
            id: id,
            locatorPath: path,
            availability: availability ?? .available(snapshot)
        )
    }

    func skill(
        name: String,
        sourceLeaf: String,
        hasCanonicalIdentity: Bool = true
    ) -> Skill {
        let origin = root.appendingPathComponent("origins/\(sourceLeaf)")
        return Skill(
            id: "local:\(sourceLeaf)",
            name: name,
            displayName: name,
            baseDescription: "",
            baseDescriptionLocale: "en",
            localizedDescription: nil,
            source: .local,
            version: nil,
            filePath: origin.appendingPathComponent("SKILL.md"),
            directoryPath: origin,
            canonicalPath: hasCanonicalIdentity
                ? root.appendingPathComponent("library/\(sourceLeaf)")
                : nil,
            compatibleAgents: [],
            tags: [],
            markdownContent: "",
            frontmatter: [:]
        )
    }

    func collection(id: UUID, skills: [Skill]) -> ProjectBindingCollectionSnapshot {
        ProjectBindingCollectionSnapshot(
            id: id,
            memberSkillIDs: skills.map(\.persistenceID)
        )
    }

    func binding(
        id: UUID,
        projectID: UUID,
        collectionID: UUID,
        destinationID: String? = nil
    ) -> ProjectBindingIntentSnapshot {
        ProjectBindingIntentSnapshot(
            id: id,
            projectID: projectID,
            collectionID: collectionID,
            destinationIDs: [destinationID ?? destination.id]
        )
    }

    func graph(
        projects: [ProjectBindingProjectSnapshot],
        bindings: [ProjectBindingIntentSnapshot],
        collections: [ProjectBindingCollectionSnapshot],
        skills: [Skill]
    ) -> ExpectedProjectGraph {
        ProjectBindingService.buildExpectedGraph(ProjectBindingGraphInput(
            projects: projects,
            bindings: bindings,
            collections: collections,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: root.appendingPathComponent("library"),
            homeURL: root.appendingPathComponent("home")
        ))
    }

    func disk(
        for graph: ExpectedProjectGraph,
        object: ProjectFilesystemObjectObservation,
        destinationState: ProjectDestinationDirectoryState? = nil,
        source: ProjectCanonicalSourceObservation = .available
    ) -> ProjectBindingDiskSnapshot {
        let link = graph.links[0]
        return ProjectBindingDiskSnapshot(
            canonicalSources: [link.canonicalSourceURL.path: source],
            destinations: [
                link.key.physicalDestinationPath: ProjectDestinationDiskSnapshot(
                    projectID: link.key.projectID,
                    physicalPath: link.key.physicalDestinationPath,
                    volumeSupportsCaseSensitiveNames: link.volumeSupportsCaseSensitiveNames,
                    state: destinationState ?? .available(entries: [
                        ProjectDirectoryEntryObservation(
                            name: link.key.linkName,
                            object: object
                        ),
                    ])
                ),
            ],
            exactObjects: [link.linkURL.path: object]
        )
    }
}

struct ProjectBindingGraphTests {
    private let fixture = ProjectBindingTestFixture()

    @Test
    func coalescesSameSourceAcrossCollectionsAndPreservesEveryReference() throws {
        let projectID = fixture.uuid(1)
        let collectionA = fixture.uuid(2)
        let collectionB = fixture.uuid(3)
        let bindingA = fixture.uuid(4)
        let bindingB = fixture.uuid(5)
        let skill = fixture.skill(name: "Deploy", sourceLeaf: "deploy")

        let graph = fixture.graph(
            projects: [fixture.project(id: projectID)],
            bindings: [
                fixture.binding(id: bindingB, projectID: projectID, collectionID: collectionB),
                fixture.binding(id: bindingA, projectID: projectID, collectionID: collectionA),
            ],
            collections: [
                fixture.collection(id: collectionA, skills: [skill]),
                fixture.collection(id: collectionB, skills: [skill]),
            ],
            skills: [skill]
        )

        let link = try #require(graph.links.first)
        #expect(graph.links.count == 1)
        #expect(graph.conflicts.isEmpty)
        #expect(link.bindingIDs == [bindingA, bindingB])
        #expect(link.destinationIDs == [fixture.destination.id])
        #expect(link.skillIDs == [skill.persistenceID])
        #expect(link.key.linkName == "deploy")
    }

    @Test
    func differentSourcesAtOnePhysicalLinkConflictEveryBindingWithoutAWinner() {
        let projectID = fixture.uuid(10)
        let collectionA = fixture.uuid(11)
        let collectionB = fixture.uuid(12)
        let bindingA = fixture.uuid(13)
        let bindingB = fixture.uuid(14)
        let first = fixture.skill(name: "Deploy!", sourceLeaf: "first")
        let second = fixture.skill(name: "Deploy?", sourceLeaf: "second")

        let graph = fixture.graph(
            projects: [fixture.project(id: projectID)],
            bindings: [
                fixture.binding(id: bindingA, projectID: projectID, collectionID: collectionA),
                fixture.binding(id: bindingB, projectID: projectID, collectionID: collectionB),
            ],
            collections: [
                fixture.collection(id: collectionA, skills: [first]),
                fixture.collection(id: collectionB, skills: [second]),
            ],
            skills: [first, second]
        )

        #expect(graph.links.isEmpty)
        #expect(graph.conflicts.count == 2)
        #expect(graph.conflicts.map(\.bindingIDs) == [[bindingA], [bindingB]])
        for conflict in graph.conflicts {
            guard case let .differentCanonicalSources(sources) = conflict.kind else {
                Issue.record("Expected a different-source conflict")
                continue
            }
            #expect(sources.count == 2)
        }
    }

    @Test
    func existingSanitizerAloneDefinesCaseAndNonLatinCollisions() {
        let cases = [
            ("Foo", "foo", "foo"),
            ("你好", "世界", "unnamed-skill"),
        ]

        for (offset, names) in cases.enumerated() {
            let projectID = fixture.uuid(20 + offset * 10)
            let first = fixture.skill(name: names.0, sourceLeaf: "case-\(offset)-a")
            let second = fixture.skill(name: names.1, sourceLeaf: "case-\(offset)-b")
            let collectionA = fixture.uuid(21 + offset * 10)
            let collectionB = fixture.uuid(22 + offset * 10)
            let graph = fixture.graph(
                projects: [fixture.project(id: projectID, caseSensitive: true)],
                bindings: [
                    fixture.binding(id: fixture.uuid(23 + offset * 10), projectID: projectID, collectionID: collectionA),
                    fixture.binding(id: fixture.uuid(24 + offset * 10), projectID: projectID, collectionID: collectionB),
                ],
                collections: [
                    fixture.collection(id: collectionA, skills: [first]),
                    fixture.collection(id: collectionB, skills: [second]),
                ],
                skills: [first, second]
            )

            #expect(graph.links.isEmpty)
            #expect(graph.conflicts.count == 2)
            #expect(SymlinkInstaller.sanitize(names.0) == names.2)
            #expect(SymlinkInstaller.sanitize(names.1) == names.2)
        }
    }

    @Test
    func nfcAndNfdNamesAreNotNormalizedBeyondTheSanitizer() throws {
        let projectID = fixture.uuid(50)
        let nfc = fixture.skill(name: "é", sourceLeaf: "nfc")
        let nfd = fixture.skill(name: "e\u{301}", sourceLeaf: "nfd")
        let collection = fixture.uuid(51)

        let graph = fixture.graph(
            projects: [fixture.project(id: projectID)],
            bindings: [fixture.binding(id: fixture.uuid(52), projectID: projectID, collectionID: collection)],
            collections: [fixture.collection(id: collection, skills: [nfc, nfd])],
            skills: [nfc, nfd]
        )

        #expect(graph.conflicts.isEmpty)
        #expect(graph.links.map(\.key.linkName).sorted() == ["e", "unnamed-skill"])
    }

    @Test
    func stableEligibleDestinationStillFailsClosedWithoutCanaryQualification() throws {
        let projectID = fixture.uuid(60)
        let collectionID = fixture.uuid(61)
        let skill = fixture.skill(name: "Review", sourceLeaf: "review")
        let candidateDestinationID = "github-project-skills"
        let graph = fixture.graph(
            projects: [fixture.project(id: projectID)],
            bindings: [fixture.binding(
                id: fixture.uuid(62),
                projectID: projectID,
                collectionID: collectionID,
                destinationID: candidateDestinationID
            )],
            collections: [fixture.collection(id: collectionID, skills: [skill])],
            skills: [skill]
        )

        #expect(graph.links.isEmpty)
        let conflict = try #require(graph.conflicts.first)
        #expect(conflict.kind == .unsupportedDestination(candidateDestinationID))
    }

    @Test
    func unresolvedCanonicalCandidatesNeverCoalesceDifferentSkills() {
        let projectID = fixture.uuid(63)
        let first = fixture.skill(
            name: "你好",
            sourceLeaf: "unresolved-a",
            hasCanonicalIdentity: false
        )
        let second = fixture.skill(
            name: "世界",
            sourceLeaf: "unresolved-b",
            hasCanonicalIdentity: false
        )
        let collectionA = fixture.uuid(64)
        let collectionB = fixture.uuid(65)
        let graph = fixture.graph(
            projects: [fixture.project(id: projectID)],
            bindings: [
                fixture.binding(id: fixture.uuid(66), projectID: projectID, collectionID: collectionA),
                fixture.binding(id: fixture.uuid(67), projectID: projectID, collectionID: collectionB),
            ],
            collections: [
                fixture.collection(id: collectionA, skills: [first]),
                fixture.collection(id: collectionB, skills: [second]),
            ],
            skills: [first, second]
        )

        #expect(graph.links.isEmpty)
        #expect(graph.conflicts.count == 2)
        for conflict in graph.conflicts {
            guard case let .differentCanonicalSources(identities) = conflict.kind else {
                Issue.record("Expected unresolved canonical identities to conflict")
                continue
            }
            #expect(identities.count == 2)
            #expect(identities.allSatisfy { $0.hasPrefix("unresolved-skill:") })
        }
    }

    @Test
    func missingRecordsAndNestedRootValidationRemainDiagnostics() {
        let availableProjectID = fixture.uuid(70)
        let nestedProjectID = fixture.uuid(71)
        let absentProjectID = fixture.uuid(72)
        let missingCollectionID = fixture.uuid(73)
        let missingSkillCollectionID = fixture.uuid(74)
        let existingProjectID = fixture.uuid(75)
        let nestedIssue = BoundProjectIssue.overlaps(existingProjectID: existingProjectID)
        let ghostID = "path:/missing/ghost"

        let graph = fixture.graph(
            projects: [
                fixture.project(id: availableProjectID),
                fixture.project(
                    id: nestedProjectID,
                    name: "project/nested",
                    availability: .unavailable(nestedIssue)
                ),
            ],
            bindings: [
                fixture.binding(id: fixture.uuid(76), projectID: absentProjectID, collectionID: missingCollectionID),
                fixture.binding(id: fixture.uuid(77), projectID: nestedProjectID, collectionID: missingCollectionID),
                fixture.binding(id: fixture.uuid(78), projectID: availableProjectID, collectionID: missingCollectionID),
                fixture.binding(id: fixture.uuid(79), projectID: availableProjectID, collectionID: missingSkillCollectionID),
            ],
            collections: [
                ProjectBindingCollectionSnapshot(
                    id: missingSkillCollectionID,
                    memberSkillIDs: [ghostID]
                ),
            ],
            skills: []
        )

        #expect(graph.links.isEmpty)
        #expect(graph.unavailableProjects.count == 2)
        #expect(graph.unavailableProjects.contains {
            $0.projectID == absentProjectID && $0.reason == .missingRecord
        })
        #expect(graph.unavailableProjects.contains {
            $0.projectID == nestedProjectID && $0.reason == .validationFailed(nestedIssue)
        })
        #expect(graph.conflicts.contains { $0.kind == .missingCollection(missingCollectionID) })
        #expect(graph.conflicts.contains { $0.kind == .missingSkill(ghostID) })
    }
}
