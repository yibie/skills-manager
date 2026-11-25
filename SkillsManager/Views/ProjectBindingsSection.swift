import SwiftUI

enum ProjectBindingLinkPresentation: Equatable, Sendable {
    case checking
    case linked
    case needsCreate(Int)
    case needsRetarget(Int)
    case conflict(Int)
    case unavailable(BoundProjectIssue)

    var needsAttention: Bool {
        switch self {
        case .checking, .linked:
            false
        case .needsCreate, .needsRetarget, .conflict, .unavailable:
            true
        }
    }
}

struct ProjectBindingProjectCleanupPresentation: Equatable, Sendable {
    let staleLinkCount: Int
    let unresolvedLinkCount: Int

    static let clear = ProjectBindingProjectCleanupPresentation(
        staleLinkCount: 0,
        unresolvedLinkCount: 0
    )

    var needsAttention: Bool {
        staleLinkCount > 0 || unresolvedLinkCount > 0
    }
}

enum ProjectBindingReaderPresentation: Equatable, Sendable {
    case checking
    case noKnownConflict
    case compatibilityNotes(Int)
    case needsAttention(actionCount: Int, compatibilityNoteCount: Int)

    var needsAttention: Bool {
        if case .needsAttention = self { return true }
        return false
    }

    var compatibilityNoteCount: Int {
        switch self {
        case let .compatibilityNotes(count): count
        case let .needsAttention(_, count): count
        case .checking, .noKnownConflict: 0
        }
    }
}

struct ProjectBindingPresentation: Identifiable, Equatable, Sendable {
    let id: UUID
    let projectID: UUID
    let collectionID: UUID
    let projectName: String
    let projectPath: String
    let collectionName: String
    let destinationLabels: [String]
    let linkState: ProjectBindingLinkPresentation
    var projectCleanupState: ProjectBindingProjectCleanupPresentation = .clear
    let readerState: ProjectBindingReaderPresentation
    let manageGitExclude: Bool
    let gitExcludeNeedsAttention: Bool
    /// Native config: pending or blocked writes, untrusted Pi project, hidden Amp Collections.
    var nativeConfigNotes: [String] = []

    var needsAttention: Bool {
        linkState.needsAttention
            || projectCleanupState.needsAttention
            || readerState.needsAttention
            || gitExcludeNeedsAttention
            || !nativeConfigNotes.isEmpty
    }
}

struct CollectionProjectBindingSummary: Equatable, Sendable {
    let projectCount: Int
    let needsAttentionProjectCount: Int
    let compatibilityNoteCount: Int

    static let empty = CollectionProjectBindingSummary(
        projectCount: 0,
        needsAttentionProjectCount: 0,
        compatibilityNoteCount: 0
    )
}

enum ProjectBindingPresentationSupport {
    static func presentations(
        bindings: [ProjectCollectionBindingRecord],
        projects: [BoundProjectRecord],
        collections: [CollectionRecord],
        changeSet: ProjectBindingChangeSet?,
        readerVersionAssessments: [String: ReaderVersionAssessment] = [:]
    ) -> [ProjectBindingPresentation] {
        let projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        let collectionsByID = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0) })

        return bindings.map { binding in
            let project = projectsByID[binding.projectID]
            let projectPath = project?.path ?? ""
            let projectName = projectPath.isEmpty
                ? String(localized: "Missing Project")
                : URL(fileURLWithPath: projectPath).lastPathComponent
            return ProjectBindingPresentation(
                id: binding.id,
                projectID: binding.projectID,
                collectionID: binding.collectionID,
                projectName: projectName,
                projectPath: projectPath,
                collectionName: collectionsByID[binding.collectionID]?.name
                    ?? String(localized: "Missing Collection"),
                destinationLabels: binding.destinationIDs.map(destinationLabel).sorted(),
                linkState: linkState(for: binding, changeSet: changeSet),
                projectCleanupState: projectCleanupState(
                    projectID: binding.projectID,
                    changeSet: changeSet
                ),
                readerState: readerState(
                    for: binding,
                    changeSet: changeSet,
                    readerVersionAssessments: readerVersionAssessments
                ),
                manageGitExclude: project?.manageGitExclude ?? false,
                gitExcludeNeedsAttention: changeSet?.gitExcludeProbes.contains {
                    $0.projectID == binding.projectID
                        && ProjectBindingService.gitExcludeNeedsAttention($0.state)
                } ?? false,
                nativeConfigNotes: nativeConfigNotes(for: binding, changeSet: changeSet)
            )
        }
        .sorted {
            if $0.projectName != $1.projectName {
                return $0.projectName.localizedStandardCompare($1.projectName) == .orderedAscending
            }
            if $0.collectionName != $1.collectionName {
                return $0.collectionName.localizedStandardCompare($1.collectionName) == .orderedAscending
            }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    static func summary(
        collectionID: UUID,
        presentations: [ProjectBindingPresentation]
    ) -> CollectionProjectBindingSummary {
        let relevant = presentations.filter { $0.collectionID == collectionID }
        return CollectionProjectBindingSummary(
            projectCount: Set(relevant.map(\.projectID)).count,
            needsAttentionProjectCount: Set(
                relevant.filter(\.needsAttention).map(\.projectID)
            ).count,
            compatibilityNoteCount: relevant.reduce(0) {
                $0 + $1.readerState.compatibilityNoteCount
            }
        )
    }

    private static func nativeConfigNotes(
        for binding: ProjectCollectionBindingRecord,
        changeSet: ProjectBindingChangeSet?
    ) -> [String] {
        guard let changeSet else { return [] }
        let pending = changeSet.configOperations.filter {
            $0.bindingIDs.contains(binding.id) && $0.action == .enable
        }.map { operation -> String in
            let harness = AgentRegistry.agent(id: operation.harnessID)?.displayName ?? operation.harnessID
            if let reason = operation.blockedReason ?? operation.change?.refusal.map(ProjectNativeConfigPlanner.describe) {
                return "\(harness): \(reason)"
            }
            return String.localizedStringWithFormat(String(localized: "%@ project config is not applied yet. Reapply to write it."), harness)
        }
        let status = changeSet.configNotices.filter {
            $0.projectID == binding.projectID && $0.collectionID == binding.collectionID
        }.flatMap { notice in
            let harness = AgentRegistry.agent(id: notice.harnessID)?.displayName ?? notice.harnessID
            return notice.text.map { "\(harness): \($0)" }
        }
        return pending + status
    }

    private static func linkState(
        for binding: ProjectCollectionBindingRecord,
        changeSet: ProjectBindingChangeSet?
    ) -> ProjectBindingLinkPresentation {
        guard let changeSet else { return .checking }
        if let unavailable = changeSet.unavailableProjects.first(where: {
            $0.bindingIDs.contains(binding.id)
        }) {
            switch unavailable.reason {
            case .missingRecord:
                return .unavailable(.projectUnavailable)
            case let .validationFailed(issue):
                return .unavailable(issue)
            }
        }
        let conflicts = changeSet.conflicts.filter { $0.bindingIDs.contains(binding.id) }
        if !conflicts.isEmpty { return .conflict(conflicts.count) }
        let retargets = changeSet.linksToRetarget.filter { $0.bindingIDs.contains(binding.id) }
        if !retargets.isEmpty { return .needsRetarget(retargets.count) }
        let creates = changeSet.linksToCreate.filter { $0.bindingIDs.contains(binding.id) }
        if !creates.isEmpty { return .needsCreate(creates.count) }
        return .linked
    }

    private static func projectCleanupState(
        projectID: UUID,
        changeSet: ProjectBindingChangeSet?
    ) -> ProjectBindingProjectCleanupPresentation {
        guard let changeSet else { return .clear }
        return ProjectBindingProjectCleanupPresentation(
            staleLinkCount: changeSet.linksToRemove.filter {
                $0.projectID == projectID
            }.count,
            unresolvedLinkCount: changeSet.unresolvedOwnedLinks.filter {
                $0.projectID == projectID
            }.count
        )
    }

    private static func readerState(
        for binding: ProjectCollectionBindingRecord,
        changeSet: ProjectBindingChangeSet?,
        readerVersionAssessments: [String: ReaderVersionAssessment]
    ) -> ProjectBindingReaderPresentation {
        guard let changeSet else { return .checking }
        let diagnostics = changeSet.readerOutcomes.filter {
            $0.bindingIDs.contains(binding.id)
        }.flatMap(\.diagnostics)
        let surfaceIDs = Set(binding.destinationIDs.flatMap { destinationID in
            AgentRegistry.skillDestinations.first(where: { $0.id == destinationID })?
                .readerSurfaceIDs ?? []
        })
        let versions = surfaceIDs.compactMap { readerVersionAssessments[$0] }
        let actionCount = diagnostics.filter { $0.severity == .actionRequired }.count
            + versions.filter(\.requiresAction).count
        let noteCount = diagnostics.filter { $0.severity == .compatibilityNote }.count
            + versions.filter(\.isCompatibilityNote).count
        if actionCount > 0 {
            return .needsAttention(
                actionCount: actionCount,
                compatibilityNoteCount: noteCount
            )
        }
        if noteCount > 0 { return .compatibilityNotes(noteCount) }
        return .noKnownConflict
    }

    private static func destinationLabel(_ destinationID: String) -> String {
        if let harnessID = NativeProjectDestination.harnessID(from: destinationID) {
            return String.localizedStringWithFormat(
                String(localized: "%@ project config"),
                AgentRegistry.agent(id: harnessID)?.displayName ?? harnessID
            )
        }
        guard let destination = AgentRegistry.skillDestinations.first(where: {
            $0.id == destinationID
        }) else { return destinationID }
        switch destination.location {
        case let .projectRelative(path): return path
        case let .homeRelative(path): return "~/\(path)"
        }
    }
}

struct ProjectBindingsSection: View {
    enum Context {
        case collection(canBind: Bool)
        case project
    }

    let context: Context
    let bindings: [ProjectBindingPresentation]
    var onBind: (() -> Void)?
    var onOpenCollection: ((UUID) -> Void)?
    var onOpenCollectionList: (() -> Void)?
    let onReapply: (ProjectBindingPresentation) -> Void
    let onUnbind: (ProjectBindingPresentation) -> Void
    let onChangeGitExclude: (ProjectBindingPresentation, Bool) -> Void
    let onChooseProjectAgain: (ProjectBindingPresentation) -> Void
    let onTryAgain: (ProjectBindingPresentation) -> Void
    let onOpenPrivacySecurity: () -> Void

    private var title: LocalizedStringKey {
        switch context {
        case .collection: "Project Bindings"
        case .project: "Bound Collections"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.headline)
                Spacer()
                if case let .collection(canBind) = context, let onBind {
                    Button("Bind to Project…", action: onBind)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!canBind)
                        .help(canBind
                            ? String(localized: "Choose a Project and review its managed Skill links.")
                            : String(localized: "Add Skills before binding this Collection to a Project."))
                        .accessibilityIdentifier("project-binding.bind")
                }
            }

            if bindings.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "link.badge.plus")
                            .foregroundStyle(.secondary)
                        Text(emptyMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    if case .project = context, let onOpenCollectionList {
                        Button("Open a Collection", action: onOpenCollectionList)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 8) {
                        ForEach(bindings) { binding in
                            bindingRow(binding)
                        }
                    }
                }
                .frame(maxHeight: 250)
            }
        }
    }

    private var emptyMessage: LocalizedStringKey {
        switch context {
        case .collection:
            "This Collection is not bound to a Project. Bind it to create managed links inside a Project."
        case .project:
            "No Collections are bound to this Project. Open a Collection to create a Binding."
        }
    }

    private func bindingRow(_ binding: ProjectBindingPresentation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(contextTitle(binding))
                        .font(.callout.weight(.semibold))
                    Text(binding.projectPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(binding.projectPath)
                }
                Spacer()
                if case .project = context, let onOpenCollection {
                    Button("Open") {
                        onOpenCollection(binding.collectionID)
                    }
                    .controlSize(.small)
                    .help("Open Collection")
                    .accessibilityLabel("Open Collection")
                }
                Button("Reapply") { onReapply(binding) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("project-binding.reapply")
                Menu {
                    Button(binding.manageGitExclude
                        ? String(localized: "Stop Managing Git Exclusions…")
                        : String(localized: "Manage Git Exclusions…")) {
                        onChangeGitExclude(binding, !binding.manageGitExclude)
                    }
                    Divider()
                    Button("Unbind…", role: .destructive) {
                        onUnbind(binding)
                    }
                    .accessibilityIdentifier("project-binding.unbind")
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .menuStyle(.borderlessButton)
                .accessibilityLabel("Project Binding actions")
            }

            Text(String.localizedStringWithFormat(
                String(localized: "Destinations: %@"),
                binding.destinationLabels.joined(separator: ", ")
            ))
            .font(.caption)
            .foregroundStyle(.secondary)

            ForEach(binding.nativeConfigNotes, id: \.self) { note in
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(ConsoleTheme.statusWarn)
                    .fixedSize(horizontal: false, vertical: true)
            }

            LabeledContent("Link state") {
                Text(linkStateText(binding.linkState))
                    .foregroundStyle(binding.linkState.needsAttention
                        ? ConsoleTheme.statusWarn
                        : Color.secondary)
            }
            .font(.caption)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Link state")
            .accessibilityValue(linkStateText(binding.linkState))
            .accessibilityIdentifier("project-binding.\(binding.id.uuidString).link-state")

            LabeledContent("Reader outcome") {
                Text(readerStateText(binding.readerState))
                    .foregroundStyle(binding.readerState.needsAttention
                        ? ConsoleTheme.statusWarn
                        : Color.secondary)
            }
            .font(.caption)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Reader outcome")
            .accessibilityValue(readerStateText(binding.readerState))
            .accessibilityIdentifier("project-binding.\(binding.id.uuidString).reader-outcome")

            if binding.projectCleanupState.needsAttention {
                LabeledContent("Project cleanup") {
                    Text(projectCleanupText(binding.projectCleanupState))
                        .foregroundStyle(ConsoleTheme.statusWarn)
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Project cleanup")
                .accessibilityValue(projectCleanupText(binding.projectCleanupState))
                .accessibilityIdentifier(
                    "project-binding.\(binding.projectID.uuidString).project-cleanup"
                )
            }

            if binding.gitExcludeNeedsAttention {
                Label("Git exclusions need attention", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(ConsoleTheme.statusWarn)
            }

            if case let .unavailable(issue) = binding.linkState {
                recoveryActions(binding, issue: issue)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .stroke(ConsoleTheme.cardBorder, lineWidth: 1)
        )
    }

    private func contextTitle(_ binding: ProjectBindingPresentation) -> String {
        switch context {
        case .collection: binding.projectName
        case .project: binding.collectionName
        }
    }

    @ViewBuilder
    private func recoveryActions(
        _ binding: ProjectBindingPresentation,
        issue: BoundProjectIssue
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(projectBindingIssueText(issue))
                .font(.caption)
                .foregroundStyle(ConsoleTheme.statusWarn)
            HStack {
                Button("Choose Project Again") { onChooseProjectAgain(binding) }
                    .controlSize(.small)
                    .accessibilityIdentifier("project-binding.choose-again")
                Button("Try Again") { onTryAgain(binding) }
                    .controlSize(.small)
                    .accessibilityIdentifier("project-binding.try-again")
                if issue == .accessDenied {
                    Button("Open Privacy & Security", action: onOpenPrivacySecurity)
                        .controlSize(.small)
                        .accessibilityIdentifier("project-binding.open-privacy")
                }
            }
        }
    }
}

func projectBindingSummaryText(_ summary: CollectionProjectBindingSummary) -> String {
    String.localizedStringWithFormat(
        String(localized: "%lld projects · %lld needs attention · %lld compatibility notes"),
        Int64(summary.projectCount),
        Int64(summary.needsAttentionProjectCount),
        Int64(summary.compatibilityNoteCount)
    )
}

private func linkStateText(_ state: ProjectBindingLinkPresentation) -> String {
    switch state {
    case .checking: String(localized: "Checking…")
    case .linked: String(localized: "Managed links are present")
    case let .needsCreate(count): String.localizedStringWithFormat(
        String(localized: "%lld missing managed links"), Int64(count)
    )
    case let .needsRetarget(count): String.localizedStringWithFormat(
        String(localized: "%lld managed links need retargeting"), Int64(count)
    )
    case let .conflict(count): String.localizedStringWithFormat(
        String(localized: "%lld filesystem conflicts"), Int64(count)
    )
    case .unavailable: String(localized: "Project is unavailable")
    }
}

private func projectCleanupText(
    _ state: ProjectBindingProjectCleanupPresentation
) -> String {
    switch (state.staleLinkCount, state.unresolvedLinkCount) {
    case let (stale, 0):
        String.localizedStringWithFormat(
            String(localized: "%lld stale managed links need cleanup"),
            Int64(stale)
        )
    case let (0, unresolved):
        String.localizedStringWithFormat(
            String(localized: "%lld unresolved managed links need review"),
            Int64(unresolved)
        )
    case let (stale, unresolved):
        String.localizedStringWithFormat(
            String(localized: "%lld stale links · %lld unresolved links"),
            Int64(stale),
            Int64(unresolved)
        )
    }
}

private func readerStateText(_ state: ProjectBindingReaderPresentation) -> String {
    switch state {
    case .checking: String(localized: "Checking…")
    case .noKnownConflict: String(localized: "No actionable Reader conflict")
    case let .compatibilityNotes(count): String.localizedStringWithFormat(
        String(localized: "%lld compatibility notes"), Int64(count)
    )
    case let .needsAttention(actionCount, compatibilityNoteCount):
        String.localizedStringWithFormat(
            String(localized: "%lld needs attention · %lld compatibility notes"),
            Int64(actionCount),
            Int64(compatibilityNoteCount)
        )
    }
}

func projectBindingIssueText(_ issue: BoundProjectIssue) -> String {
    switch issue {
    case .notFound: String(localized: "The Project folder is missing.")
    case .accessDenied: String(localized: "Skills Manager cannot access this Project.")
    case .volumeUnavailable: String(localized: "The Project volume is unavailable.")
    case .projectUnavailable: String(localized: "The Project cannot be inspected.")
    case .notDirectory: String(localized: "The saved Project path is not a folder.")
    case .identityUnavailable: String(localized: "The Project identity cannot be verified.")
    case .replaced: String(localized: "A different item now exists at the saved Project path.")
    case .scopeChanged: String(localized: "The Project Git root changed after binding.")
    case .nonTopLevel: String(localized: "The selected folder is not the top-level Git worktree.")
    case .overlaps: String(localized: "This Project overlaps another bound Project.")
    case .gitCommandFailed: String(localized: "Git could not verify this Project.")
    }
}
