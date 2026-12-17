import Foundation
import Testing
@testable import SkillsManager

struct ProjectBindingPresentationTests {
    @Test
    func collectionSummaryCountsAttentionByDistinctProject() throws {
        let collectionID = UUID()
        let projectID = UUID()
        let secondProjectID = UUID()
        let first = ProjectCollectionBindingRecord(
            projectID: projectID,
            collectionID: collectionID,
            destinationIDs: ["agents-project-skills"]
        )
        let shared = ProjectCollectionBindingRecord(
            projectID: projectID,
            collectionID: collectionID,
            destinationIDs: ["agents-project-skills"]
        )
        let second = ProjectCollectionBindingRecord(
            projectID: secondProjectID,
            collectionID: collectionID,
            destinationIDs: ["agents-project-skills"]
        )
        let projects = [
            BoundProjectRecord(id: projectID, path: "/tmp/one"),
            BoundProjectRecord(id: secondProjectID, path: "/tmp/two"),
        ]
        let collection = CollectionRecord(id: collectionID, name: "Review")
        let key = ExpectedProjectLinkKey(
            projectID: projectID,
            physicalDestinationPath: "/tmp/one/.agents/skills",
            linkName: "review"
        )
        let changeSet = changeSet(
            conflicts: [ProjectBindingConflict(
                projectID: projectID,
                bindingIDs: [first.id],
                destinationIDs: ["agents-project-skills"],
                skillIDs: ["local:review"],
                linkPath: "/tmp/one/.agents/skills/review",
                kind: .realObject
            )],
            readerOutcomes: [
                ProjectBindingReaderOutcome(
                    key: key,
                    bindingIDs: [shared.id],
                    destinationID: "agents-project-skills",
                    surfaceID: "codex-cli",
                    diagnostics: [compatibilityDiagnostic]
                ),
                ProjectBindingReaderOutcome(
                    key: ExpectedProjectLinkKey(
                        projectID: secondProjectID,
                        physicalDestinationPath: "/tmp/two/.agents/skills",
                        linkName: "review"
                    ),
                    bindingIDs: [second.id],
                    destinationID: "agents-project-skills",
                    surfaceID: "codex-cli",
                    diagnostics: [compatibilityDiagnostic]
                ),
            ]
        )
        let presentations = ProjectBindingPresentationSupport.presentations(
            bindings: [first, shared, second],
            projects: projects,
            collections: [collection],
            changeSet: changeSet
        )

        let summary = ProjectBindingPresentationSupport.summary(
            collectionID: collectionID,
            presentations: presentations
        )

        #expect(summary.projectCount == 2)
        #expect(summary.needsAttentionProjectCount == 1)
        #expect(summary.compatibilityNoteCount == 2)
        #expect(!projectBindingSummaryText(summary).contains("Healthy"))
        #expect(!projectBindingSummaryText(summary).contains("Up to date"))
    }

    @Test
    func linkAndReaderStatesRemainIndependent() {
        let collectionID = UUID()
        let projectID = UUID()
        let binding = ProjectCollectionBindingRecord(
            projectID: projectID,
            collectionID: collectionID,
            destinationIDs: ["agents-project-skills"]
        )
        let changeSet = changeSet(
            conflicts: [ProjectBindingConflict(
                projectID: projectID,
                bindingIDs: [binding.id],
                destinationIDs: ["agents-project-skills"],
                skillIDs: ["local:review"],
                linkPath: "/tmp/project/.agents/skills/review",
                kind: .realObject
            )],
            readerOutcomes: [ProjectBindingReaderOutcome(
                key: ExpectedProjectLinkKey(
                    projectID: projectID,
                    physicalDestinationPath: "/tmp/project/.agents/skills",
                    linkName: "review"
                ),
                bindingIDs: [binding.id],
                destinationID: "agents-project-skills",
                surfaceID: "codex-cli",
                diagnostics: [compatibilityDiagnostic]
            )]
        )

        let result = ProjectBindingPresentationSupport.presentations(
            bindings: [binding],
            projects: [BoundProjectRecord(id: projectID, path: "/tmp/project")],
            collections: [CollectionRecord(id: collectionID, name: "Review")],
            changeSet: changeSet
        )

        #expect(result.first?.linkState == .conflict(1))
        #expect(result.first?.readerState == .compatibilityNotes(1))
        #expect(result.first?.needsAttention == true)
    }

    @Test
    func readerVersionsKeepUnsupportedSeparateFromCompatibilityNotes() throws {
        let collectionID = UUID()
        let codexProjectID = UUID()
        let claudeProjectID = UUID()
        let codexBinding = ProjectCollectionBindingRecord(
            projectID: codexProjectID,
            collectionID: collectionID,
            destinationIDs: ["agents-project-skills"]
        )
        let claudeBinding = ProjectCollectionBindingRecord(
            projectID: claudeProjectID,
            collectionID: collectionID,
            destinationIDs: ["claude-project-skills"]
        )
        let version = try #require(SemanticReaderVersion.parse(from: "1.2.3"))
        let minimum = try #require(SemanticReaderVersion.parse(from: "2.0.0"))

        let presentations = ProjectBindingPresentationSupport.presentations(
            bindings: [codexBinding, claudeBinding],
            projects: [
                BoundProjectRecord(id: codexProjectID, path: "/tmp/codex"),
                BoundProjectRecord(id: claudeProjectID, path: "/tmp/claude"),
            ],
            collections: [CollectionRecord(id: collectionID, name: "Review")],
            changeSet: changeSet(),
            readerVersionAssessments: [
                "codex-cli": .allowedNotRevalidated(version),
                "claude-code-cli": .unsupported(installed: version, minimum: minimum),
            ]
        )

        #expect(presentations.first { $0.id == codexBinding.id }?.readerState
            == .compatibilityNotes(1))
        #expect(presentations.first { $0.id == claudeBinding.id }?.readerState
            == .needsAttention(actionCount: 1, compatibilityNoteCount: 0))
        #expect(ProjectBindingPresentationSupport.summary(
            collectionID: collectionID,
            presentations: presentations
        ) == CollectionProjectBindingSummary(
            projectCount: 2,
            needsAttentionProjectCount: 1,
            compatibilityNoteCount: 1
        ))
    }

    @Test
    func staleAndUnresolvedLinksStayProjectLevel() throws {
        let collectionID = UUID()
        let projectID = UUID()
        let binding = ProjectCollectionBindingRecord(
            projectID: projectID,
            collectionID: collectionID,
            destinationIDs: ["agents-project-skills"]
        )
        let presentations = ProjectBindingPresentationSupport.presentations(
            bindings: [binding],
            projects: [BoundProjectRecord(id: projectID, path: "/tmp/project")],
            collections: [CollectionRecord(id: collectionID, name: "Review")],
            changeSet: changeSet(
                linksToRemove: [ProjectLinkRemove(
                    ledgerID: UUID(),
                    projectID: projectID,
                    destinationID: "agents-project-skills",
                    skillID: "local:stale",
                    linkPath: "/tmp/project/.agents/skills/stale",
                    expectedRawTargetPath: "/tmp/library/stale",
                    observedRawTargetPath: "/tmp/library/stale",
                    linkWasMissing: false
                )],
                unresolvedOwnedLinks: [UnresolvedOwnedProjectLink(
                    ledgerID: UUID(),
                    projectID: projectID,
                    linkPath: "/tmp/project/.agents/skills/debt",
                    reason: .cleanupDebt
                )]
            )
        )

        let presentation = try #require(presentations.first)
        #expect(presentation.linkState == .linked)
        #expect(presentation.projectCleanupState == ProjectBindingProjectCleanupPresentation(
            staleLinkCount: 1,
            unresolvedLinkCount: 1
        ))
        #expect(presentation.needsAttention)
    }

    @Test
    func confirmationRowsDiscloseGitEntryDiffAndConflictReason() throws {
        let projectID = UUID()
        let bindingID = UUID()
        let intent = ProjectBindingIntentSnapshot(
            id: bindingID,
            projectID: projectID,
            collectionID: UUID(),
            destinationIDs: ["agents-project-skills"]
        )
        let path = "/tmp/project/.agents/skills/review"
        let preview = ProjectBindingConfirmationPreview(
            intent: intent,
            changeSet: changeSet(
                conflicts: [ProjectBindingConflict(
                    projectID: projectID,
                    bindingIDs: [bindingID],
                    destinationIDs: ["agents-project-skills"],
                    skillIDs: ["local:review"],
                    linkPath: path,
                    kind: .realObject
                )],
                gitExcludeProbes: [GitExcludeProbe(
                    projectID: projectID,
                    state: .needsApply,
                    currentEntries: ["/.agents/skills/old"],
                    desiredEntries: ["/.agents/skills/new"],
                    edit: nil
                )]
            )
        )

        let rows = projectBindingPreviewRows(preview)
        #expect(rows.contains {
            $0.title == String(localized: "Add local Git exclusion")
                && $0.detail == "/.agents/skills/new"
        })
        #expect(rows.contains {
            $0.title == String(localized: "Remove local Git exclusion")
                && $0.detail == "/.agents/skills/old"
        })
        let conflict = try #require(rows.first {
            $0.title == String(localized: "Filesystem conflict")
        })
        #expect(conflict.detail?.contains(
            String(localized: "A real file or folder occupies the managed link path")
        ) == true)
        #expect(conflict.detail?.contains(path) == true)
    }

    @Test
    func accessDeniedRoutesEveryBindValidationStageToRecovery() {
        #expect(projectBindingValidationFailureRoute(.accessDenied) == .accessRecovery)
        #expect(projectBindingValidationFailureRoute(.notFound) == .error)
        #expect(projectBindingValidationFailureRoute(.replaced) == .error)
    }

    @Test(arguments: [GitExcludeState.off, .notGitRepository])
    func previewOmitsGitExclusionsThatWillNotBeWritten(state: GitExcludeState) {
        let diff = gitExcludeEntryDiff(GitExcludeProbe(
            projectID: UUID(),
            state: state,
            currentEntries: [],
            desiredEntries: ["/.claude/settings.local.json"],
            edit: nil
        ))

        #expect(diff.added.isEmpty)
        #expect(diff.removed.isEmpty)
    }

    private var compatibilityDiagnostic: ReaderDiagnostic {
        ReaderDiagnostic(
            readerID: "codex",
            surfaceID: "codex-cli",
            kind: .codexCoexistingDuplicate(scope: .user),
            severity: .compatibilityNote,
            relatedPath: nil
        )
    }

    private func changeSet(
        linksToRemove: [ProjectLinkRemove] = [],
        conflicts: [ProjectBindingConflict] = [],
        unresolvedOwnedLinks: [UnresolvedOwnedProjectLink] = [],
        readerOutcomes: [ProjectBindingReaderOutcome] = [],
        gitExcludeProbes: [GitExcludeProbe] = []
    ) -> ProjectBindingChangeSet {
        ProjectBindingChangeSet(
            linksToCreate: [],
            linksToRemove: linksToRemove,
            linksToRetarget: [],
            excludeEntriesToAdd: [],
            excludeEntriesToRemove: [],
            conflicts: conflicts,
            unavailableProjects: [],
            unresolvedOwnedLinks: unresolvedOwnedLinks,
            readerOutcomes: readerOutcomes,
            gitExcludeProbes: gitExcludeProbes
        )
    }
}
