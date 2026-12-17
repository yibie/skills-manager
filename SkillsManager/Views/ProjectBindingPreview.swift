import SwiftUI

struct ProjectBindingDestinationOption: Identifiable, Equatable, Sendable {
    let id: String
    let path: String
    let readerSummary: String
}

struct ProjectBindingDraft: Identifiable, Equatable, Sendable {
    let id: UUID
    let collectionName: String
    let projectName: String
    let projectPath: String
    let destinations: [ProjectBindingDestinationOption]
    let allowsGitExcludeChoice: Bool
    let initialGitExcludeEnabled: Bool
}

struct ProjectBindingPreview: View {
    @Environment(\.dismiss) private var dismiss

    let draft: ProjectBindingDraft
    let buildPreview: ([String], Bool) throws -> ProjectBindingConfirmationPreview
    let onConfirm: (ProjectBindingConfirmationPreview) -> Void

    @State private var selectedDestinationIDs: Set<String>
    @State private var manageGitExclude: Bool
    @State private var preview: ProjectBindingConfirmationPreview?
    @State private var errorMessage: String?

    init(
        draft: ProjectBindingDraft,
        initialPreview: ProjectBindingConfirmationPreview? = nil,
        buildPreview: @escaping ([String], Bool) throws -> ProjectBindingConfirmationPreview,
        onConfirm: @escaping (ProjectBindingConfirmationPreview) -> Void
    ) {
        self.draft = draft
        self.buildPreview = buildPreview
        self.onConfirm = onConfirm
        // Native config is opt-in: the same agent may already read the link destination.
        _selectedDestinationIDs = State(initialValue: Set(draft.destinations.map(\.id).filter {
            !NativeProjectDestination.isNative($0)
        }))
        _manageGitExclude = State(initialValue: draft.initialGitExcludeEnabled)
        _preview = State(initialValue: initialPreview)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if let preview {
                    changePreview(preview)
                } else {
                    destinationPicker
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(ConsoleTheme.statusWarn)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("project-binding.preview.error")
                }

                Divider()
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("project-binding.preview.cancel")
                    if preview != nil {
                        Button("Back") {
                            self.preview = nil
                            errorMessage = nil
                        }
                    }
                    Spacer()
                    if let preview {
                        Button("Bind to Project") { onConfirm(preview) }
                            .buttonStyle(.borderedProminent)
                            .tint(ConsoleTheme.accent)
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("project-binding.preview.confirm")
                    } else {
                        Button("Review Changes") { preparePreview() }
                            .buttonStyle(.borderedProminent)
                            .tint(ConsoleTheme.accent)
                            .disabled(selectedDestinationIDs.isEmpty)
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("project-binding.preview.review")
                    }
                }
            }
            .padding(20)
            .navigationTitle(preview == nil
                ? String(localized: "Bind to Project")
                : String(localized: "Review Project Binding"))
        }
        .frame(minWidth: 640, minHeight: 500)
    }

    private var destinationPicker: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(draft.collectionName)
                    .font(.headline)
                Text(String.localizedStringWithFormat(
                    String(localized: "Project: %@"),
                    draft.projectName
                ))
                .font(.callout)
                Text(draft.projectPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            Text("Stable Destinations")
                .font(.headline)
            Text("Only Reader and Destination pairs with committed Stable evidence are available. Discovery can still overlap with definitions outside this Project.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(draft.destinations) { destination in
                Toggle(isOn: Binding(
                    get: { selectedDestinationIDs.contains(destination.id) },
                    set: { selected in
                        if selected {
                            selectedDestinationIDs.insert(destination.id)
                        } else {
                            selectedDestinationIDs.remove(destination.id)
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(destination.path)
                            .font(.callout.weight(.semibold))
                        Text(destination.readerSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
            }

            Divider()
            if draft.allowsGitExcludeChoice {
                Toggle("Exclude managed Project links from Git", isOn: $manageGitExclude)
                    .toggleStyle(.checkbox)
                Text("This Project-level option manages only the Skills Manager marker in Git's local exclude file. It does not edit .gitignore and affects every Binding in this Project.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LabeledContent("Git exclusions") {
                    Text(draft.initialGitExcludeEnabled
                        ? String(localized: "Managed for this Project")
                        : String(localized: "Not managed"))
                }
                .font(.callout)
                Text("Existing Bindings share this Project-level policy. Change it from a Project Binding after the Bind completes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func changePreview(_ preview: ProjectBindingConfirmationPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This will modify")
                .font(.headline)
            Text("The Binding intent is saved only after confirmation. Each filesystem and Git operation is checked again immediately before it runs.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(projectBindingPreviewRows(preview).enumerated()), id: \.offset) { _, row in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: row.symbol)
                                .foregroundStyle(row.needsAttention
                                    ? ConsoleTheme.statusWarn
                                    : Color.secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title)
                                    .font(.callout.weight(.medium))
                                if let detail = row.detail {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
    }

    private func preparePreview() {
        do {
            preview = try buildPreview(
                selectedDestinationIDs.sorted(),
                manageGitExclude
            )
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct ProjectGitExcludePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss

    let preview: ProjectGitExcludePolicyPreview
    let projectName: String
    let onConfirm: () -> Void

    private var enabling: Bool { preview.change.desiredEnabled }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(enabling
                    ? String(localized: "Skills Manager will manage one marker-scoped block in this Project's local Git exclude file.")
                    : String(localized: "Skills Manager will remove only its marker-scoped block from this Project's local Git exclude file."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                LabeledContent("Project", value: projectName)
                LabeledContent(
                    "Current policy",
                    value: preview.change.expectedEnabled
                        ? String(localized: "Managed")
                        : String(localized: "Not managed")
                )
                LabeledContent(
                    "New policy",
                    value: enabling
                        ? String(localized: "Managed")
                        : String(localized: "Not managed")
                )
                LabeledContent(
                    "Repository state",
                    value: gitExcludeStateText(preview.probe.state)
                )
                LabeledContent("Affected Bindings", value: "\(preview.change.affectedBindingIDs.count)")

                if !preview.change.affectedWorktreePaths.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Registered worktrees")
                            .font(.headline)
                        ForEach(preview.change.affectedWorktreePaths, id: \.self) {
                            Text($0)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }

                let entryDiff = gitExcludeEntryDiff(preview.probe)
                if !entryDiff.added.isEmpty || !entryDiff.removed.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Local exclusion changes")
                            .font(.headline)
                        ForEach(entryDiff.added, id: \.self) { entry in
                            Label(
                                String.localizedStringWithFormat(
                                    String(localized: "Add: %@"), entry
                                ),
                                systemImage: "plus.circle"
                            )
                        }
                        ForEach(entryDiff.removed, id: \.self) { entry in
                            Label(
                                String.localizedStringWithFormat(
                                    String(localized: "Remove: %@"), entry
                                ),
                                systemImage: "minus.circle"
                            )
                        }
                    }
                    .font(.caption)
                }

                if ProjectBindingService.gitExcludeNeedsAttention(preview.probe.state) {
                    Label(
                        "The repository state needs attention. Confirmation will revalidate it and may skip the edit.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(ConsoleTheme.statusWarn)
                }

                Spacer(minLength: 0)
                Divider()
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(enabling
                        ? String(localized: "Manage Git Exclusions")
                        : String(localized: "Remove Skills Manager Exclusions")) {
                        onConfirm()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .navigationTitle("Review Git Exclusion Policy")
        }
        .frame(minWidth: 560, minHeight: 380)
    }
}

struct ProjectBindingAccessRecoverySheet: View {
    let projectPath: String
    let onChooseAgain: () -> Void
    let onTryAgain: () -> Void
    let onOpenPrivacySecurity: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Label(
                    "Skills Manager cannot access the selected Project.",
                    systemImage: "folder.badge.questionmark"
                )
                .font(.headline)
                .foregroundStyle(ConsoleTheme.statusWarn)

                Text(projectPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                Text("Choose the Project again, retry after changing its permissions, or open Privacy & Security. No Binding has been saved.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
                Divider()
                HStack {
                    Button("Cancel", role: .cancel, action: onCancel)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("project-binding.access.cancel")
                    Button("Open Privacy & Security", action: onOpenPrivacySecurity)
                        .accessibilityIdentifier("project-binding.access.open-privacy")
                    Spacer()
                    Button("Try Again", action: onTryAgain)
                        .accessibilityIdentifier("project-binding.access.try-again")
                    Button("Choose Project Again", action: onChooseAgain)
                        .buttonStyle(.borderedProminent)
                        .tint(ConsoleTheme.accent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("project-binding.access.choose-again")
                }
            }
            .padding(20)
            .navigationTitle("Project Access Required")
        }
        .frame(minWidth: 620, minHeight: 320)
    }
}

struct ProjectBindingPreviewRow: Equatable {
    let symbol: String
    let title: String
    let detail: String?
    let needsAttention: Bool
}

func projectBindingPreviewRows(
    _ preview: ProjectBindingConfirmationPreview
) -> [ProjectBindingPreviewRow] {
    let changeSet = preview.changeSet
    var rows = changeSet.linksToCreate.map {
        ProjectBindingPreviewRow(
            symbol: "plus.circle",
            title: String(localized: "Create managed link"),
            detail: $0.linkPath,
            needsAttention: false
        )
    }
    rows += changeSet.linksToRetarget.map {
        ProjectBindingPreviewRow(
            symbol: "arrow.triangle.2.circlepath",
            title: String(localized: "Retarget managed link"),
            detail: $0.linkPath,
            needsAttention: false
        )
    }
    rows += changeSet.linksToRemove.map {
        ProjectBindingPreviewRow(
            symbol: "minus.circle",
            title: String(localized: "Remove managed link"),
            detail: $0.linkPath,
            needsAttention: false
        )
    }
    rows += changeSet.conflicts.map {
        let reason = projectBindingConflictText($0.kind)
        let detail = $0.linkPath.map { path in
            reason + "\n" + String.localizedStringWithFormat(
                String(localized: "Path: %@"), path
            )
        } ?? reason
        return ProjectBindingPreviewRow(
            symbol: "exclamationmark.triangle",
            title: String(localized: "Filesystem conflict"),
            detail: detail,
            needsAttention: true
        )
    }
    rows += changeSet.unavailableProjects.map {
        let detail: String
        switch $0.reason {
        case .missingRecord:
            detail = String(localized: "The Project record is missing.")
        case let .validationFailed(issue):
            detail = projectBindingIssueText(issue)
        }
        return ProjectBindingPreviewRow(
            symbol: "folder.badge.questionmark",
            title: String(localized: "Project unavailable"),
            detail: detail,
            needsAttention: true
        )
    }
    rows += changeSet.unresolvedOwnedLinks.map {
        ProjectBindingPreviewRow(
            symbol: "exclamationmark.arrow.triangle.2.circlepath",
            title: String(localized: "Unresolved managed link"),
            detail: $0.linkPath,
            needsAttention: true
        )
    }
    rows += changeSet.gitExcludeProbes.flatMap { probe in
        let diff = gitExcludeEntryDiff(probe)
        return diff.added.map {
            ProjectBindingPreviewRow(
                symbol: "plus.circle",
                title: String(localized: "Add local Git exclusion"),
                detail: $0,
                needsAttention: false
            )
        } + diff.removed.map {
            ProjectBindingPreviewRow(
                symbol: "minus.circle",
                title: String(localized: "Remove local Git exclusion"),
                detail: $0,
                needsAttention: false
            )
        }
    }
    rows += changeSet.gitExcludeProbes.filter {
        ProjectBindingService.gitExcludeNeedsAttention($0.state)
    }.map {
        ProjectBindingPreviewRow(
            symbol: "arrow.triangle.branch",
            title: String(localized: "Git exclusions"),
            detail: gitExcludeStateText($0.state),
            needsAttention: ProjectBindingService.gitExcludeNeedsAttention($0.state)
        )
    }
    rows += changeSet.readerOutcomes.flatMap { outcome in
        outcome.diagnostics.map { diagnostic in
            ProjectBindingPreviewRow(
                symbol: "text.magnifyingglass",
                title: String.localizedStringWithFormat(
                    String(localized: "Reader outcome: %@"),
                    outcome.surfaceID
                ),
                detail: localizedReaderDiagnosticText(diagnostic),
                needsAttention: diagnostic.severity == .actionRequired
            )
        }
    }
    rows += projectNativeConfigRows(changeSet.configOperations)
    if rows.isEmpty {
        rows.append(ProjectBindingPreviewRow(
            symbol: "checkmark.circle",
            title: String(localized: "No filesystem changes are required"),
            detail: String(localized: "Confirming still records the Project Binding intent."),
            needsAttention: false
        ))
    }
    return rows
}

/// One row per native config operation: the file, whether it is created or tracked by Git,
/// the absolute paths it will hold, and anything that blocks it.
func projectNativeConfigRows(_ operations: [ProjectNativeConfigOperation]) -> [ProjectBindingPreviewRow] {
    operations.map { operation in
        let harness = AgentRegistry.agent(id: operation.harnessID)?.displayName ?? operation.harnessID
        let title = operation.action == .enable
            ? String.localizedStringWithFormat(String(localized: "Enable %@ in %@ project config"), operation.collectionName, harness)
            : String.localizedStringWithFormat(String(localized: "Remove %@ from %@ project config"), operation.collectionName, harness)
        let details = projectNativeConfigDetails(operation)
        let exposesPaths = operation.files.contains { $0.tracked == true && !$0.absolutePaths.isEmpty }
        return ProjectBindingPreviewRow(
            symbol: operation.isBlocked ? "exclamationmark.triangle" : (operation.action == .enable ? "plus.circle" : "minus.circle"),
            title: title,
            detail: details.joined(separator: "\n"),
            needsAttention: operation.isBlocked || exposesPaths
        )
    }
}

func projectNativeConfigDetails(_ operation: ProjectNativeConfigOperation) -> [String] {
    var lines: [String] = []
    if let reason = operation.blockedReason {
        lines.append(reason)
    } else if let refusal = operation.change?.refusal {
        lines.append(ProjectNativeConfigPlanner.describe(refusal))
    }
    for file in operation.files {
        lines.append(file.created
            ? String.localizedStringWithFormat(String(localized: "Creates %@"), file.path)
            : String.localizedStringWithFormat(String(localized: "Edits %@"), file.path))
        if !file.absolutePaths.isEmpty {
            lines.append(String.localizedStringWithFormat(
                String(localized: "Holds absolute paths from this Mac: %@"),
                file.absolutePaths.joined(separator: ", ")
            ))
        }
        switch file.tracked {
        case true?:
            lines.append(String(localized: "Git tracks this file. A commit shares these paths with everyone who clones the project."))
        case false?, nil:
            break
        }
    }
    lines += operation.change?.notes ?? []
    lines += operation.notes
    for command in operation.change?.followUps ?? [] {
        lines.append(String.localizedStringWithFormat(String(localized: "Then: %@"), command.summary))
    }
    return lines
}

struct GitExcludeEntryDiff: Equatable, Sendable {
    let added: [String]
    let removed: [String]
}

enum ProjectBindingValidationFailureRoute: Equatable, Sendable {
    case accessRecovery
    case error
}

func projectBindingValidationFailureRoute(
    _ issue: BoundProjectIssue
) -> ProjectBindingValidationFailureRoute {
    issue == .accessDenied ? .accessRecovery : .error
}

func gitExcludeEntryDiff(_ probe: GitExcludeProbe) -> GitExcludeEntryDiff {
    // Nothing is written in these states, but the probe still carries the entries it would want.
    if probe.state == .off || probe.state == .notGitRepository {
        return GitExcludeEntryDiff(added: [], removed: [])
    }
    let current = Set(probe.currentEntries)
    let desired = Set(probe.desiredEntries)
    return GitExcludeEntryDiff(
        added: desired.subtracting(current).sorted(),
        removed: current.subtracting(desired).sorted()
    )
}

func localizedReaderDiagnosticText(_ diagnostic: ReaderDiagnostic) -> String {
    switch diagnostic.kind {
    case .noKnownConflict:
        String(localized: "No known same-name conflict")
    case let .claudeSameSourceAtAnotherScope(scope):
        String.localizedStringWithFormat(
            String(localized: "Same source at Claude %@ scope"), scope.rawValue
        )
    case let .claudeShadowedByDifferentSource(scope):
        String.localizedStringWithFormat(
            String(localized: "Project Skill is shadowed by a different Claude %@ definition"),
            scope.rawValue
        )
    case let .codexCoexistingDuplicate(scope):
        String.localizedStringWithFormat(
            String(localized: "Same source also exists at Codex %@ scope"), scope.rawValue
        )
    case let .codexCoexistingConflict(scope):
        String.localizedStringWithFormat(
            String(localized: "Different source coexists at Codex %@ scope"), scope.rawValue
        )
    case let .invocationSelectionUnverified(scope):
        String.localizedStringWithFormat(
            String(localized: "Invocation selection is unverified at Codex %@ scope"), scope.rawValue
        )
    case let .environmentNotFullyVerifiable(scopeID, reason):
        String.localizedStringWithFormat(
            String(localized: "%1$@ could not be fully verified: %2$@"), scopeID, reason
        )
    case .claudeCommandNameCollisionSkillWins:
        String(localized: "A same-name .claude/commands entry exists; the Skill invocation wins")
    }
}

func gitExcludeStateText(_ state: GitExcludeState) -> String {
    switch state {
    case .off:
        String(localized: "Not managed")
    case .notGitRepository:
        String(localized: "Not a Git repository")
    case .inSync:
        String(localized: "Managed marker matches the Project")
    case .needsApply:
        String(localized: "Managed marker needs to be updated")
    case .markerModifiedExternally:
        String(localized: "Managed marker was modified outside Skills Manager")
    case let .sharedWorktreePolicyBlocked(paths):
        String.localizedStringWithFormat(
            String(localized: "Blocked because this repository has %lld registered worktrees"),
            Int64(paths.count)
        )
    case .accessDenied:
        String(localized: "Skills Manager cannot access the Git exclude file")
    case let .gitUnavailable(message):
        String.localizedStringWithFormat(
            String(localized: "Git state could not be verified: %@"),
            message
        )
    }
}

func projectBindingConflictText(_ kind: ProjectBindingConflictKind) -> String {
    switch kind {
    case .missingCollection:
        String(localized: "The Collection no longer exists")
    case let .missingSkill(skillID):
        String.localizedStringWithFormat(
            String(localized: "The Skill no longer exists: %@"), skillID
        )
    case let .unsupportedDestination(destinationID):
        String.localizedStringWithFormat(
            String(localized: "The Destination is no longer supported: %@"), destinationID
        )
    case .differentCanonicalSources:
        String(localized: "Same-name Skills resolve to different Library sources")
    case let .canonicalSourceMissing(path):
        String.localizedStringWithFormat(
            String(localized: "The Library source is missing: %@"), path
        )
    case let .canonicalSourceUnavailable(path):
        String.localizedStringWithFormat(
            String(localized: "The Library source cannot be inspected: %@"), path
        )
    case let .destinationUnavailable(path):
        String.localizedStringWithFormat(
            String(localized: "The Destination cannot be inspected: %@"), path
        )
    case .destinationIsNotDirectory:
        String(localized: "The Destination path is not a folder")
    case .directoryNameCollision:
        String(localized: "Skill names collide on this filesystem")
    case .realObject:
        String(localized: "A real file or folder occupies the managed link path")
    case let .wrongSourceSymlink(rawTargetPath):
        String.localizedStringWithFormat(
            String(localized: "An existing symbolic link points elsewhere: %@"), rawTargetPath
        )
    case .unownedCanonicalLink:
        String(localized: "The symbolic link is not owned by Skills Manager")
    }
}
