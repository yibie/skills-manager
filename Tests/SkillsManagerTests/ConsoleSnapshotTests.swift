import AppKit
import SwiftUI
import Testing
@testable import SkillsManager

/// Offscreen visual-acceptance for the control center and collection detail
/// (same parked-NSWindow harness as AgentHomeSnapshotTests). PNGs land in /tmp:
///   xcodebuild -project SkillsManager.xcodeproj -scheme SkillsManager -destination 'platform=macOS' -only-testing:SkillsManagerTests/ConsoleSnapshotTests test
struct ConsoleSnapshotTests {
    @MainActor
    private func renderPNG<V: View>(_ view: V, size: NSSize) throws -> Data {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderBack(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        hosting.layoutSubtreeIfNeeded()
        defer { window.orderOut(nil) }
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @MainActor
    private func sampleCollections() -> [CollectionRecord] {
        [
            CollectionRecord(
                name: "iOS 开发",
                sortOrder: 0,
                memberSkillIDs: Skill.mockSkills.map(\.id),
                mountedAgentIDs: ["claude-code"]
            ),
            CollectionRecord(name: "写作", sortOrder: 1, memberSkillIDs: [], mountedAgentIDs: []),
        ]
    }

    @Test @MainActor
    func controlCenterWall() throws {
        let png = try renderPNG(ControlCenterView(
            collections: sampleCollections(),
            skills: Skill.mockSkills,
            detectedAgents: [],
            statusFor: { _, _ in .mounted },
            onOpen: { _ in },
            onCreate: { _ in },
            onToggleAgent: { _, _, _ in },
            onReapply: { _, _ in },
            onRename: { _, _ in },
            onDelete: { _, _ in }
        ), size: NSSize(width: 720, height: 640))
        try png.write(to: URL(fileURLWithPath: "/tmp/console.png"))
    }

    @Test @MainActor
    func collectionDetail() throws {
        let collection = sampleCollections()[0]
        let png = try renderPNG(CollectionDetailView(
            collection: collection,
            skills: Skill.mockSkills,
            detectedAgents: [],
            statusFor: { _ in .mounted },
            selectedSkill: .constant(nil),
            onToggleAgent: { _, _ in },
            onReapply: { _ in },
            onAddMembers: { _ in },
            onRemoveMember: { _ in },
            onInstall: { _ in },
            onUninstall: { _ in },
            onToggleStar: { _ in }
        ), size: NSSize(width: 560, height: 800))
        try png.write(to: URL(fileURLWithPath: "/tmp/collection-detail.png"))
    }

    @Test @MainActor
    func projectBindingsStateWall() throws {
        let collectionID = UUID()
        let typical = ProjectBindingPresentation(
            id: UUID(),
            projectID: UUID(),
            collectionID: collectionID,
            projectName: "ExampleProject",
            projectPath: "/Users/example/ExampleProject",
            collectionName: "Release Engineering",
            destinationLabels: [".agents/skills"],
            linkState: .linked,
            readerState: .compatibilityNotes(1),
            manageGitExclude: true,
            gitExcludeNeedsAttention: false
        )
        let denied = ProjectBindingPresentation(
            id: UUID(),
            projectID: UUID(),
            collectionID: collectionID,
            projectName: "PrivateProject",
            projectPath: "/Users/example/Documents/PrivateProject",
            collectionName: "Release Engineering",
            destinationLabels: [".claude/skills"],
            linkState: .unavailable(.accessDenied),
            readerState: .noKnownConflict,
            manageGitExclude: false,
            gitExcludeNeedsAttention: false
        )
        let png = try renderPNG(
            ProjectBindingsSection(
                context: .collection(canBind: true),
                bindings: [typical, denied],
                onBind: {},
                onOpenCollection: nil,
                onOpenCollectionList: nil,
                onReapply: { _ in },
                onUnbind: { _ in },
                onChangeGitExclude: { _, _ in },
                onChooseProjectAgain: { _ in },
                onTryAgain: { _ in },
                onOpenPrivacySecurity: {}
            )
            .padding(20)
            .frame(width: 640),
            size: NSSize(width: 640, height: 520)
        )
        #expect(png.count > 20_000)
        try png.write(to: URL(fileURLWithPath: "/tmp/project-bindings-state-wall.png"))
    }

    @Test @MainActor
    func projectBindingConfirmationWall() throws {
        let projectID = UUID()
        let bindingID = UUID()
        let key = ExpectedProjectLinkKey(
            projectID: projectID,
            physicalDestinationPath: "/Users/example/ExampleProject/.agents/skills",
            linkName: "release-notes"
        )
        let intent = ProjectBindingIntentSnapshot(
            id: bindingID,
            projectID: projectID,
            collectionID: UUID(),
            destinationIDs: ["agents-project-skills"]
        )
        let preview = ProjectBindingConfirmationPreview(
            intent: intent,
            changeSet: ProjectBindingChangeSet(
                linksToCreate: [ProjectLinkCreate(
                    key: key,
                    linkPath: "/Users/example/ExampleProject/.agents/skills/release-notes",
                    targetPath: "/Users/example/.agents/skills/release-notes",
                    bindingIDs: [bindingID],
                    destinationIDs: ["agents-project-skills"],
                    skillIDs: ["local:release-notes"],
                    existingLedgerID: nil
                )],
                linksToRemove: [],
                linksToRetarget: [],
                excludeEntriesToAdd: ["/.agents/skills/release-notes"],
                excludeEntriesToRemove: [],
                conflicts: [],
                unavailableProjects: [],
                unresolvedOwnedLinks: [],
                readerOutcomes: [ProjectBindingReaderOutcome(
                    key: key,
                    bindingIDs: [bindingID],
                    destinationID: "agents-project-skills",
                    surfaceID: "codex-cli",
                    diagnostics: [ReaderDiagnostic(
                        readerID: "codex",
                        surfaceID: "codex-cli",
                        kind: .codexCoexistingDuplicate(scope: .user),
                        severity: .compatibilityNote,
                        relatedPath: nil
                    )]
                )],
                gitExcludeProbes: []
            )
        )
        let draft = ProjectBindingDraft(
            id: UUID(),
            collectionName: "Release Engineering",
            projectName: "ExampleProject",
            projectPath: "/Users/example/ExampleProject",
            destinations: [ProjectBindingDestinationOption(
                id: "agents-project-skills",
                path: ".agents/skills",
                readerSummary: "codex-cli · 0.148.0, not revalidated"
            )],
            allowsGitExcludeChoice: true,
            initialGitExcludeEnabled: true
        )
        let png = try renderPNG(
            ProjectBindingPreview(
                draft: draft,
                initialPreview: preview,
                buildPreview: { _, _ in preview },
                onConfirm: { _ in }
            ),
            size: NSSize(width: 700, height: 560)
        )
        #expect(png.count > 20_000)
        try png.write(to: URL(fileURLWithPath: "/tmp/project-binding-confirmation-wall.png"))
    }
}
