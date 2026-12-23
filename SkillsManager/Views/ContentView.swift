import SwiftUI
import SwiftData
import AppKit
import UniformTypeIdentifiers

private enum PendingProjectLifecycleAction: Identifiable {
    case members(collectionName: String, ProjectCollectionMemberChangePreview)
    case removeBindings(title: String, ProjectBindingRemovalPreview)
    case deleteCollection(
        collectionName: String,
        preview: ProjectCollectionDeletionPreview,
        unmountFirst: Bool
    )
    case deleteSkill(skill: Skill, preview: ProjectLibrarySkillDeletionPreview, useTrash: Bool)
    case retryDebt(ProjectBindingDebtPreview)
    case dismissDebt(ProjectBindingDebtPreview)
    case reapply(ProjectBindingBatchPreview)
    case cleanStale(ProjectBindingBatchPreview)

    var id: String {
        switch self {
        case let .members(_, preview): "members-\(preview.collectionID.uuidString)"
        case let .removeBindings(_, preview):
            "remove-bindings-\(preview.bindings.map(\.id.uuidString).joined(separator: "-"))"
        case let .deleteCollection(_, preview, _): "collection-\(preview.collectionID.uuidString)"
        case let .deleteSkill(_, preview, _): "skill-\(preview.skillID)"
        case let .retryDebt(preview):
            "retry-debt-\(preview.ledgers.map(\.id.uuidString).joined(separator: "-"))"
        case let .dismissDebt(preview):
            "dismiss-debt-\(preview.ledgers.map(\.id.uuidString).joined(separator: "-"))"
        case .reapply: "reapply"
        case .cleanStale: "clean-stale"
        }
    }
}

private struct ProjectLifecycleCompensationError: LocalizedError {
    let operationError: Error
    let compensationError: Error

    var errorDescription: String? {
        String(localized: "The Skill source operation failed: \(operationError.localizedDescription) Restoring Collection membership also failed: \(compensationError.localizedDescription)")
    }
}

private struct ProjectLifecycleRemovalError: LocalizedError {
    let operationError: Error

    var errorDescription: String? {
        String(localized: "The Skill source operation failed: \(operationError.localizedDescription) Collection membership was restored, but Project links already cleaned were not recreated automatically. Review the preview and use Reapply All.")
    }
}

private struct ProjectBindingUIError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

private struct QueuedSkillDeletion {
    let skill: Skill
    let useTrash: Bool
}

private struct PendingLegacyMountMigration: Identifiable {
    let changeSet: LegacyMountMigrationChangeSet

    var id: String {
        switch changeSet.phase {
        case .createOfficialLinks: "create-official-links"
        case .cleanupLegacyLinks: "cleanup-legacy-links"
        }
    }
}

private enum ProjectPickerPurpose {
    case scan
    case bind(collectionID: UUID)
    case reauthorize(projectID: UUID)
}

private struct PendingProjectBindingSetup: Identifiable {
    let id: UUID
    let collectionID: UUID
    let projectID: UUID
    let proposedProject: ProposedBoundProject?
    let draft: ProjectBindingDraft
    let initialPreview: ProjectBindingConfirmationPreview?
}

private struct PendingProjectGitExclude: Identifiable {
    let preview: ProjectGitExcludePolicyPreview

    var id: UUID { preview.change.projectID }
}

private struct PendingProjectBindingAccessRecovery: Identifiable {
    let id = UUID()
    let collectionID: UUID
    let projectURL: URL
}

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale
    @Query private var skillRecords: [SkillRecord]
    @Query(sort: \CollectionRecord.sortOrder) private var collectionRecords: [CollectionRecord]
    @Query private var boundProjectRecords: [BoundProjectRecord]
    @Query private var projectBindingRecords: [ProjectCollectionBindingRecord]
    @Query private var managedProjectLinkRecords: [ManagedProjectLinkRecord]
    @Query private var nativeHarnessSettings: [NativeHarnessSettingsRecord]
    @AppStorage(AppSettings.descriptionLanguageModeKey) private var descriptionLanguageMode = DescriptionLanguageMode.system.rawValue
    @AppStorage(AppSettings.manualDescriptionLocaleKey) private var manualDescriptionLocale = ""

    @State private var store = SkillStore()
    @State private var selectedFilter: SidebarFilter = .controlCenter
    @State private var selectedSkill: Skill? = nil
    @State private var selectedAgentDoc: AgentDoc? = nil
    @State private var selectedConflict: SkillConflict? = nil
    @State private var selectedDiscoverSkillID: String? = nil
    @State private var pendingDiscoverTrySkill: DiscoverSkill? = nil
    @State private var pendingCollectionAdd: CollectionAddRequest? = nil
    @State private var pendingDetailRemoval: Skill? = nil
    /// A Collection just created from Control Center: its detail opens with the Skill picker.
    @State private var memberPickerCollectionID: UUID? = nil
    @State private var skillSearchText = ""
    @State private var isNewAgentDocPresented = false
    @State private var isAgentDocTargetsPresented = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var projectPickerPurpose: ProjectPickerPurpose?
    /// The purpose of a picker that just closed. SwiftUI may clear `isPresented` before it calls
    /// the completion handler (seen on macOS 27), so the handler must not rely on
    /// `projectPickerPurpose` alone.
    @State private var closedProjectPickerPurpose: ProjectPickerPurpose?
    @State private var pendingProjectLifecycle: PendingProjectLifecycleAction?
    @State private var pendingGlobalMountReaderImpact: GlobalMountReaderImpactPreview?
    @State private var pendingNativeChange: NativeCollectionService.Preview?
    @State private var pendingAgentSwitch: MountToNativeSwitch.Plan?
    @State private var pendingImport: ImportRequest?
    @State private var isSwitchingAgent = false
    @State private var pendingAmpAgentsToggle: Bool?
    @State private var pendingLegacyMountMigration: PendingLegacyMountMigration?
    @State private var pendingProjectBindingSetup: PendingProjectBindingSetup?
    @State private var pendingProjectGitExclude: PendingProjectGitExclude?
    @State private var pendingProjectBindingAccessRecovery:
        PendingProjectBindingAccessRecovery?
    @State private var projectBindingChangeSet: ProjectBindingChangeSet?
    @State private var readerVersionAssessments: [String: ReaderVersionAssessment] = [:]
    @State private var queuedSkillDeletions: [QueuedSkillDeletion] = []
    @State private var isProcessingQueuedSkillDeletion = false

    private var resolvedDiscoverSkills: [DiscoverSkill] {
        store.discoverableSkills.map { store.discoverableSkillDetails[$0.id] ?? $0 }
    }

    private var resolvedDiscoverSearchResults: [DiscoverSkill] {
        store.discoverSearchResults.map { store.discoverableSkillDetails[$0.id] ?? $0 }
    }

    private var selectedDiscoverSkill: DiscoverSkill? {
        guard let selectedDiscoverSkillID else { return nil }
        if let detail = store.discoverableSkillDetails[selectedDiscoverSkillID] {
            return detail
        }
        return (resolvedDiscoverSkills + resolvedDiscoverSearchResults)
            .first { $0.id == selectedDiscoverSkillID }
    }

    private var currentSelectedSkill: Skill? {
        guard let selectedSkill else { return nil }
        switch selectedFilter {
        case .project:
            return store.projectSkills.first { $0.id == selectedSkill.id } ?? selectedSkill
        case .discover, .agentDocs, .conflicts, .controlCenter:
            return selectedSkill
        case .all, .installed, .starred, .trial, .agent, .source, .collection:
            return store.skills.first { $0.id == selectedSkill.id } ?? selectedSkill
        }
    }

    private var detectedAgents: [AgentDefinition] {
        #if DEBUG
        if usesUIStateMatrixFixture { return Self.uiStateMatrixAgents }
        #endif
        return AgentRegistry.installedAgents()
    }

    private var unresolvedProjectLinks: [ManagedProjectLinkRecord] {
        managedProjectLinkRecords.filter { $0.typedCleanupState == .unresolved }
    }

    private var projectNames: [UUID: String] {
        Dictionary(uniqueKeysWithValues: boundProjectRecords.map {
            ($0.id, URL(fileURLWithPath: $0.path).lastPathComponent)
        })
    }

    private var projectBindingPresentations: [ProjectBindingPresentation] {
        ProjectBindingPresentationSupport.presentations(
            bindings: projectBindingRecords,
            projects: boundProjectRecords,
            collections: collectionRecords,
            changeSet: projectBindingChangeSet,
            readerVersionAssessments: readerVersionAssessments
        )
    }

    private var currentProjectBindingPresentations: [ProjectBindingPresentation] {
        guard let projectID = currentBoundProjectID else { return [] }
        return projectBindingPresentations.filter { $0.projectID == projectID }
    }

    private var currentBoundProjectID: UUID? {
        guard let projectURL = store.currentProjectURL else { return nil }
        let selectedPath = projectURL.standardizedFileURL.path
        if let exact = boundProjectRecords.first(where: {
            URL(fileURLWithPath: $0.path).standardizedFileURL.path == selectedPath
        }) {
            return exact.id
        }
        guard case let .success(snapshot) = BoundProjectSupport.inspectNewRoot(at: projectURL)
        else { return nil }
        return boundProjectRecords.first {
            $0.volumeIdentifier == snapshot.volumeIdentifier
                && $0.fileResourceIdentifier == snapshot.fileResourceIdentifier
        }?.id
    }

    private var hasLegacyCodexMountIntent: Bool {
        collectionRecords.contains { $0.mountedAgentIDs.contains("codex") }
    }

    private var usesUIStateMatrixFixture: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-state-matrix")
        #else
        false
        #endif
    }

    private var uiStateMatrixPreferredColorScheme: ColorScheme? {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-state-matrix-dark") ? .dark : nil
        #else
        nil
        #endif
    }

    var body: some View {
        splitView
        .environment(\.skillDeletionNeedsPreview, skillDeletionNeedsPreview)
        .environment(\.sharedSkillSearchText, $skillSearchText)
        .preferredColorScheme(uiStateMatrixPreferredColorScheme)
        .onChange(of: selectedFilter) {
            selectedSkill = nil
            selectedAgentDoc = nil
            selectedDiscoverSkillID = nil
            selectedConflict = nil
        }
        .fileImporter(
            isPresented: Binding(
                get: { projectPickerPurpose != nil },
                set: {
                    if !$0 {
                        closedProjectPickerPurpose = projectPickerPurpose
                        projectPickerPurpose = nil
                    }
                }
            ),
            allowedContentTypes: [.folder]
        ) { result in
            guard !usesUIStateMatrixFixture else { return }
            handleProjectPickerResult(result)
        }
        .toolbar {
            // One group shares a single toolbar background instead of a large bubble per button.
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    pendingImport = ImportRequest(preselected: [])
                } label: {
                    Label("Import Skills…", systemImage: "tray.and.arrow.down")
                }
                .disabled(usesUIStateMatrixFixture)
                .help("Move chosen Skills into the Skills Manager library")
                Menu {
                    ForEach(NativeCollectionService.supportedHarnessIDs, id: \.self) { harnessID in
                        let name = AgentRegistry.agent(id: harnessID)?.displayName ?? harnessID
                        let isNative = NativeHarnessSettingsRecord.mode(of: harnessID, in: nativeHarnessSettings) == .native
                        // A partial switch leaves native Collections with the mode still on links.
                        let hasNativeEdges = NativeCollectionService.nativeEdges(modelContext: modelContext)
                            .contains { $0.agentID == harnessID }
                        Button(isNative ? String(localized: "\(name): Move Remaining Collections to Native…") : String(localized: "\(name): Load Natively…")) {
                            prepareAgentSwitch(harnessID, .toNative, keepLinks: false)
                        }
                        if isNative || hasNativeEdges {
                            Button("\(name): Switch Back to Links…") {
                                prepareAgentSwitch(harnessID, .toMount, keepLinks: false)
                            }
                        }
                    }
                    if NativeHarnessSettingsRecord.mode(of: AmpNativeAdapter.harnessID, in: nativeHarnessSettings) == .native {
                        Divider()
                        let hidden = nativeHarnessSettings.first { $0.harnessID == AmpNativeAdapter.harnessID }?
                            .disableGlobalAgentsSkills == true
                        Button(hidden ? String(localized: "Amp: Show ~/.config/agents/skills Again…") : String(localized: "Amp: Hide ~/.config/agents/skills…")) {
                            pendingAmpAgentsToggle = !hidden
                        }
                    }
                } label: {
                    Label("Agent Loading", systemImage: "arrow.left.arrow.right")
                }
                .disabled(usesUIStateMatrixFixture || isSwitchingAgent)
                .menuIndicator(.hidden)
                .help("Move an agent between links and loading from the Skills Manager library")

                // Only when there is something to apply, clean or unbind.
                if !(projectBindingRecords.isEmpty && managedProjectLinkRecords.isEmpty) {
                    Menu {
                        Button("Reapply All") {
                            prepareReapplyAll()
                        }
                        Button("Clean Stale Links") {
                            prepareCleanStaleLinks()
                        }
                        if !projectBindingRecords.isEmpty {
                            Divider()
                            Menu("Unbind Project Collection") {
                                ForEach(projectBindingRecords.sorted {
                                    bindingMenuLabel($0) < bindingMenuLabel($1)
                                }, id: \.id) { binding in
                                    Button(bindingMenuLabel(binding)) {
                                        prepareBindingRemoval(binding)
                                    }
                                }
                            }
                        }
                        if !unresolvedProjectLinks.isEmpty {
                            Divider()
                            Button("Retry Unresolved Links") {
                                prepareUnresolvedDebt(retry: true)
                            }
                            Button("Dismiss Unresolved Link Records", role: .destructive) {
                                prepareUnresolvedDebt(retry: false)
                            }
                        }
                    } label: {
                        Label("Project Bindings", systemImage: "link.badge.plus")
                    }
                    .help("Preview explicit Project Binding changes")
                    .menuIndicator(.hidden)
                }

                if hasLegacyCodexMountIntent {
                    Menu {
                        Button("Create Official Codex Links…") {
                            prepareLegacyMountMigration(.createOfficialLinks)
                        }
                        Button("Clean Up Legacy Codex Links…", role: .destructive) {
                            prepareLegacyMountMigration(.cleanupLegacyLinks)
                        }
                    } label: {
                        Label("Codex Mount Migration", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .help("Preview migration from ~/.codex/skills to ~/.agents/skills")
                    .menuIndicator(.hidden)
                }

                Button {
                    projectPickerPurpose = .scan
                } label: {
                    Label("Open Project", systemImage: "folder.badge.plus")
                }
                .disabled(usesUIStateMatrixFixture)
                .help("Open a project folder to scan for local skills")
            }
        }
        .sheet(item: $pendingDiscoverTrySkill) { skill in
            DiscoverTryView(skill: skill) {
                pendingDiscoverTrySkill = nil
                Task { await store.installDiscoverSkill(skill) }
            }
        }
        .sheet(isPresented: $isNewAgentDocPresented) {
            NewAgentDocView { fileName, content in
                await store.createAgentDoc(fileName: fileName, content: content)
            }
        }
        .sheet(isPresented: $isAgentDocTargetsPresented) {
            if let projectURL = store.currentProjectURL {
                AgentDocTargetsView(projectURL: projectURL, manifest: store.agentDocsManifest) { targets in
                    await store.setAgentDocTargets(targets)
                }
            }
        }
        .sheet(item: $pendingCollectionAdd) { request in
            CollectionPickerSheet(
                collections: collectionRecords,
                onPick: { collection in
                    let newIDs = request.skills.filter { skill in
                        !collection.memberSkillIDs.contains(where: {
                            CollectionSupport.memberID($0, matches: skill, skills: store.skills)
                        })
                    }.map(\.persistenceID)
                    if !newIDs.isEmpty {
                        requestCollectionMemberChange(
                            collection,
                            desiredMemberSkillIDs: collection.memberSkillIDs + newIDs
                        )
                    }
                },
                onCreate: { name in
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    let id = UUID()
                    let record = CollectionRecord(
                        id: id,
                        name: trimmed,
                        sortOrder: collectionRecords.count,
                        memberSkillIDs: request.skills.map(\.persistenceID),
                        slug: CollectionSlug.unique(for: id, taken: Set(collectionRecords.map(\.slug)))
                    )
                    modelContext.insert(record)
                    refreshCollectionMountStatuses()
                }
            )
        }
        .sheet(item: $pendingProjectLifecycle, onDismiss: {
            if isProcessingQueuedSkillDeletion {
                isProcessingQueuedSkillDeletion = false
            }
            presentNextQueuedSkillDeletion()
        }) { action in
            projectLifecyclePreviewSheet(action)
        }
        .sheet(item: $pendingGlobalMountReaderImpact) { preview in
            GlobalMountReaderImpactSheet(
                preview: preview,
                projectNames: projectNames,
                onConfirm: { confirmGlobalMountReaderImpact(preview) }
            )
        }
        .sheet(item: $pendingImport) { request in
            let service = LibraryImportService.live(modelContext: modelContext, openProject: store.currentProjectURL)
            ImportSkillsSheet(
                service: service,
                skills: store.skills,
                preselected: request.preselected,
                runImport: { preview in
                    // Re-check against a fresh scan; rebuild native Collections afterwards.
                    await store.reloadSkills()
                    let result = service.execute(preview, skills: store.skills)
                    await store.reloadSkills()
                    refreshCollectionMountStatuses()
                    refreshProjectBindingOverview()
                    return result
                }
            )
        }
        .sheet(item: $pendingAgentSwitch) { plan in
            MountToNativeSwitchSheet(
                plan: plan,
                collectionName: { id in collectionRecords.first { $0.id == id }?.name ?? id.uuidString },
                onKeepLinksChange: { keep in prepareAgentSwitch(plan.harnessID, plan.direction, keepLinks: keep) },
                onConfirm: { executeAgentSwitch(plan) }
            )
        }
        .confirmationDialog(
            ampToggleTitle,
            isPresented: Binding(get: { pendingAmpAgentsToggle != nil }, set: { if !$0 { pendingAmpAgentsToggle = nil } }),
            titleVisibility: .visible
        ) {
            Button(ampToggleButton) {
                if let enabled = pendingAmpAgentsToggle { setAmpAgentsToggle(enabled) }
                pendingAmpAgentsToggle = nil
            }
            Button("Cancel", role: .cancel) { pendingAmpAgentsToggle = nil }
        } message: {
            Text(ampToggleMessage)
        }
        .sheet(item: $pendingNativeChange) { preview in
            NativeChangePreviewSheet(
                preview: preview,
                harnessName: AgentRegistry.agent(id: preview.harnessID)?.displayName ?? preview.harnessID,
                skillName: { id in
                    store.skills.first { $0.persistenceID == id || $0.id == id }?.name ?? id
                },
                onConfirm: { applyNativeChange(preview) },
                onImportMembers: { ids in pendingImport = ImportRequest(preselected: Set(ids)) }
            )
        }
        .sheet(item: $pendingLegacyMountMigration) { pending in
            LegacyMountMigrationPreviewSheet(
                changeSet: pending.changeSet,
                onConfirm: { executeLegacyMountMigration(pending.changeSet) }
            )
        }
        .sheet(item: $pendingProjectBindingSetup) { setup in
            ProjectBindingPreview(
                draft: setup.draft,
                initialPreview: setup.initialPreview,
                buildPreview: { destinationIDs, manageGitExclude in
                    try buildProjectBindingPreview(
                        setup,
                        destinationIDs: destinationIDs,
                        manageGitExclude: manageGitExclude
                    )
                },
                onConfirm: confirmProjectBinding
            )
        }
        .sheet(item: $pendingProjectGitExclude) { pending in
            ProjectGitExcludePreviewSheet(
                preview: pending.preview,
                projectName: projectNames[pending.id] ?? pending.id.uuidString,
                onConfirm: { confirmProjectGitExclude(pending.preview) }
            )
        }
        .sheet(item: $pendingProjectBindingAccessRecovery) { pending in
            ProjectBindingAccessRecoverySheet(
                projectPath: pending.projectURL.path,
                onChooseAgain: {
                    pendingProjectBindingAccessRecovery = nil
                    projectPickerPurpose = .bind(collectionID: pending.collectionID)
                },
                onTryAgain: {
                    pendingProjectBindingAccessRecovery = nil
                    prepareProjectBinding(
                        collectionID: pending.collectionID,
                        projectURL: pending.projectURL
                    )
                },
                onOpenPrivacySecurity: openPrivacySecurity,
                onCancel: { pendingProjectBindingAccessRecovery = nil }
            )
        }
        .task {
            #if DEBUG
            if usesUIStateMatrixFixture {
                seedUIStateMatrixFixture()
                return
            }
            #endif
            // The Discover catalog takes seconds to load; nothing below depends on it.
            async let discover: Void = store.reloadDiscoverableSkillsDirectory()
            await store.reloadSkills()
            reconcileCollectionMemberIDs()
            refreshCollectionMountStatuses()
            refreshProjectBindingOverview()
            store.merge(records: skillRecords)
            store.startWatchingSkillDirectories()
            await discover
            store.startDiscoverDirectoryRefreshLoop()
        }
        .onChange(of: skillRecords) {
            guard !usesUIStateMatrixFixture else { return }
            store.merge(records: skillRecords)
        }
        .onChange(of: collectionRecords) {
            // The sidebar tag carries the name: follow a rename, leave a deleted Collection.
            if case let .collection(id, name) = selectedFilter {
                if let record = collectionRecords.first(where: { $0.id == id }) {
                    if record.name != name { selectedFilter = .collection(id, name: record.name) }
                } else {
                    selectedFilter = .controlCenter
                }
            }
            refreshCollectionMountStatuses()
            refreshProjectBindingOverview()
        }
        .onChange(of: boundProjectRecords) {
            refreshProjectBindingOverview()
        }
        .onChange(of: projectBindingRecords) {
            refreshProjectBindingOverview()
        }
        .onChange(of: managedProjectLinkRecords) {
            refreshProjectBindingOverview()
        }
        .onChange(of: skillPlacementSignature) {
            guard !usesUIStateMatrixFixture else { return }
            // 文件 watcher 重扫 / ⌘R 后重算状态灯(如 link 被手动删掉 → 黄灯)
            reconcileCollectionMemberIDs()
            refreshCollectionMountStatuses()
            refreshProjectBindingOverview()
        }
        .onChange(of: descriptionLanguageMode) {
            guard !usesUIStateMatrixFixture else { return }
            Task {
                await store.refreshLocalizedDescriptions(using: locale)
                store.startDiscoverHomeTranslationPrewarm(using: locale)
            }
        }
        .onChange(of: manualDescriptionLocale) {
            guard !usesUIStateMatrixFixture else { return }
            Task {
                await store.refreshLocalizedDescriptions(using: locale)
                store.startDiscoverHomeTranslationPrewarm(using: locale)
            }
        }
        .onChange(of: locale.identifier) {
            guard !usesUIStateMatrixFixture else { return }
            Task {
                await store.refreshLocalizedDescriptions(using: locale)
                store.startDiscoverHomeTranslationPrewarm(using: locale)
            }
        }
        .alert("Error", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .alert("Local Copy Modified", isPresented: Binding(
            get: { store.pendingUpdateOverwrite != nil },
            set: { if !$0 { store.pendingUpdateOverwrite = nil } }
        )) {
            Button("Update Anyway", role: .destructive) {
                if let skill = store.pendingUpdateOverwrite {
                    store.pendingUpdateOverwrite = nil
                    guard !usesUIStateMatrixFixture else { return }
                    Task { await store.updateSkill(skill, confirmedOverwrite: true) }
                }
            }
            Button("Cancel", role: .cancel) { store.pendingUpdateOverwrite = nil }
        } message: {
            Text("The contents of “\(store.pendingUpdateOverwrite?.displayName ?? "")” differ from the installed record. Updating replaces local changes with the remote version; the replaced copy is kept in .skills-manager-history beside the Library directory.")
        }
        .focusedSceneValue(\.skillCommandActions, SkillCommandActions(
            refresh: { refreshSkillsCommand() },
            toggleStar: currentSelectedSkill.map { skill in { toggleStar(for: skill) } },
            isStarred: currentSelectedSkill?.isStarred ?? false
        ))
    }

    private var usesWorkspaceSplit: Bool {
        if selectedFilter == .controlCenter { return true }
        if case .collection = selectedFilter { return true }
        return false
    }

    private var inspectorPresented: Binding<Bool> {
        Binding(
            get: { currentSelectedSkill != nil },
            set: { if !$0 { selectedSkill = nil } }
        )
    }

    @ViewBuilder
    private func projectLifecyclePreviewSheet(
        _ action: PendingProjectLifecycleAction
    ) -> some View {
        switch action {
        case let .members(collectionName, preview):
            ProjectBindingLifecyclePreviewSheet(
                title: String(localized: "Apply Collection Changes?"),
                message: String(localized: "“\(collectionName)” changed. Apply the new membership to \(preview.affectedProjectIDs.count) bound project(s), or save it for later Reapply."),
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: String(localized: "Apply to \(preview.affectedProjectIDs.count) Projects"),
                secondaryTitle: String(localized: "Later"),
                onPrimary: { applyMemberChange(preview, choice: .apply) },
                onSecondary: { applyMemberChange(preview, choice: .later) },
                unownedLinkPreview: prepareUnownedLinkRemoval,
                onRemoveUnownedLink: removeUnownedLink
            )
        case let .removeBindings(title, preview):
            ProjectBindingLifecyclePreviewSheet(
                title: String(localized: "Unbind Project Collection?"),
                message: String(localized: "Unbinding \(title) removes only Skills Manager-owned Project links. Changed, inaccessible, or unowned items keep the Binding for retry."),
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: String(localized: "Clean Up and Unbind"),
                secondaryTitle: preview.candidateLedgerIDs.isEmpty
                    ? String(localized: "Forget Binding and Leave Files Unmanaged")
                    : String(localized: "Forget Binding and Leave \(preview.candidateLedgerIDs.count) Unresolved Record(s)"),
                primaryIsDestructive: true,
                secondaryIsDestructive: true,
                onPrimary: { removeBindings(preview, forceForget: false) },
                onSecondary: { removeBindings(preview, forceForget: true) },
                unownedLinkPreview: prepareUnownedLinkRemoval,
                onRemoveUnownedLink: removeUnownedLink
            )
        case let .deleteCollection(collectionName, preview, unmountFirst):
            ProjectBindingLifecyclePreviewSheet(
                title: String(localized: "Delete Collection?"),
                message: (unmountFirst
                    ? String(localized: "Deleting “\(collectionName)” removes only Skills Manager-owned Project links and its current global Mount links. Any inaccessible or changed links keep the Collection by default.")
                    : String(localized: "Deleting “\(collectionName)” removes only Skills Manager-owned Project links. Any inaccessible or changed links keep the Collection by default."))
                    + nativeDeletionText(collectionID: preview.collectionID),
                changeSet: preview.removal.changeSet,
                projectNames: projectNames,
                readerOutcomeChanges: unmountFirst
                    ? preview.globalMountReaderImpacts.flatMap(\.readerOutcomeChanges)
                    : [],
                primaryTitle: String(localized: "Clean Up and Delete"),
                secondaryTitle: preview.removal.candidateLedgerIDs.isEmpty
                    ? String(localized: "Delete Anyway and Leave Files Unmanaged")
                    : String(localized: "Delete Anyway and Leave \(preview.removal.candidateLedgerIDs.count) Unresolved Record(s)"),
                primaryIsDestructive: true,
                secondaryIsDestructive: true,
                onPrimary: {
                    deleteCollection(
                        preview,
                        unmountFirst: unmountFirst,
                        forceForget: false
                    )
                },
                onSecondary: {
                    deleteCollection(
                        preview,
                        unmountFirst: unmountFirst,
                        forceForget: true
                    )
                },
                unownedLinkPreview: prepareUnownedLinkRemoval,
                onRemoveUnownedLink: removeUnownedLink
                ,
                option: preview.expectedMountedAgentIDs.isEmpty ? nil : (
                    title: String(localized: "Also remove its links from \(mountedAgentNames(preview.expectedMountedAgentIDs))"),
                    isOn: Binding(
                        get: { unmountFirst },
                        set: { pendingProjectLifecycle = .deleteCollection(
                            collectionName: collectionName,
                            preview: preview,
                            unmountFirst: $0
                        ) }
                    )
                )
            )
        case let .deleteSkill(skill, preview, useTrash):
            ProjectBindingLifecyclePreviewSheet(
                title: useTrash ? String(localized: "Move Skill to Trash?") : String(localized: "Delete Library Skill?"),
                message: String(localized: "“\(skill.displayName)” belongs to \(preview.affectedCollectionIDs.count) Collection(s) and \(preview.affectedProjectIDs.count) bound project(s). Project links are cleaned before the Skill source is removed."),
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: useTrash ? String(localized: "Clean Up and Move to Trash") : String(localized: "Clean Up and Delete"),
                secondaryTitle: preview.candidateLedgerIDs.isEmpty
                    ? String(localized: "Delete Anyway and Leave Files Unmanaged")
                    : String(localized: "Delete Anyway and Leave \(preview.candidateLedgerIDs.count) Unresolved Record(s)"),
                primaryIsDestructive: true,
                secondaryIsDestructive: true,
                onPrimary: {
                    deleteSkill(
                        skill,
                        preview: preview,
                        useTrash: useTrash,
                        allowDebt: false
                    )
                },
                onSecondary: {
                    deleteSkill(
                        skill,
                        preview: preview,
                        useTrash: useTrash,
                        allowDebt: true
                    )
                },
                unownedLinkPreview: prepareUnownedLinkRemoval,
                onRemoveUnownedLink: removeUnownedLink
            )
        case let .retryDebt(preview):
            ProjectBindingLifecyclePreviewSheet(
                title: String(localized: "Retry Unresolved Links?"),
                message: String(localized: "Retries only the exact unresolved records shown here. Every path and raw target is checked again before a filesystem change."),
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: String(localized: "Retry Unresolved Links"),
                onPrimary: { retryDebt(preview) },
                unownedLinkPreview: prepareUnownedLinkRemoval,
                onRemoveUnownedLink: removeUnownedLink
            )
        case let .dismissDebt(preview):
            ProjectBindingLifecyclePreviewSheet(
                title: String(localized: "Dismiss Unresolved Link Records?"),
                message: String(localized: "This forgets only the exact Skills Manager ledger records shown here. Files on disk are not removed and will no longer be managed."),
                changeSet: debtDismissalChangeSet(preview),
                projectNames: projectNames,
                primaryTitle: String(localized: "Dismiss Records"),
                primaryIsDestructive: true,
                onPrimary: { dismissDebt(preview) }
            )
        case let .reapply(preview):
            ProjectBindingLifecyclePreviewSheet(
                title: String(localized: "Reapply Project Bindings?"),
                message: String(localized: "Creates missing managed links and retargets owned links. Stale links and unowned objects are not removed."),
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: String(localized: "Reapply All"),
                onPrimary: { executeBatch(preview) },
                unownedLinkPreview: prepareUnownedLinkRemoval,
                onRemoveUnownedLink: removeUnownedLink
            )
        case let .cleanStale(preview):
            ProjectBindingLifecyclePreviewSheet(
                title: String(localized: "Clean Stale Project Links?"),
                message: String(localized: "Removes only links recorded in the Skills Manager ledger whose exact raw targets still match. Unowned links and unresolved debt are left untouched."),
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: String(localized: "Clean Stale Links"),
                primaryIsDestructive: true,
                onPrimary: { executeBatch(preview) },
                unownedLinkPreview: prepareUnownedLinkRemoval,
                onRemoveUnownedLink: removeUnownedLink
            )
        }
    }

    @ViewBuilder
    private var splitView: some View {
        if usesWorkspaceSplit {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebarColumn
            } detail: {
                if case .collection = selectedFilter {
                    primaryColumn
                        .inspector(isPresented: inspectorPresented) {
                            detailContent
                                .inspectorColumnWidth(min: 320, ideal: 380, max: 520)
                        }
                } else {
                    primaryColumn
                }
            }
        } else {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebarColumn
            } content: {
                // Wide enough for a row's badges (Translated, Installed, source, installs).
                primaryColumn
                    .navigationSplitViewColumnWidth(min: 300, ideal: 340)
            } detail: {
                detailContent
            }
        }
    }

    private var sidebarColumn: some View {
        SidebarView(
            selectedFilter: Binding(
                get: { selectedFilter },
                set: { filter in
                    guard !usesUIStateMatrixFixture || filter == .controlCenter else { return }
                    selectedFilter = filter
                }
            ),
            skills: store.skills,
            detectedAgents: detectedAgents,
            discoverableCount: store.discoverableSkillTotal,
            projectSkillCount: store.projectSkills.count,
            agentDocCount: store.agentDocs.count,
            conflictCount: store.conflicts.count,
            currentProjectURL: store.currentProjectURL,
            showsOnlyControlCenter: usesUIStateMatrixFixture,
            collections: collectionRecords.map {
                SidebarCollection(
                    id: $0.id,
                    name: $0.name,
                    memberCount: $0.memberSkillIDs.count,
                    isMounted: !$0.mountedAgentIDs.isEmpty
                )
            }
        )
        .navigationSplitViewColumnWidth(min: 200, ideal: 220)
    }

    @ViewBuilder
    private var primaryColumn: some View {
        if selectedFilter == .controlCenter {
            ControlCenterView(
                collections: collectionRecords,
                skills: store.skills,
                detectedAgents: detectedAgents,
                statusFor: { store.mountStatus(collectionID: $0.id, agentID: $1) },
                mountReportFor: { store.mountReport(collectionID: $0.id, agentID: $1) },
                isNativeRouteFor: { usesNativeRoute(collection: $0, agentID: $1) },
                projectBindingSummaryFor: { collection in
                    ProjectBindingPresentationSupport.summary(
                        collectionID: collection.id,
                        presentations: projectBindingPresentations
                    )
                },
                onOpen: { selectedFilter = .collection($0.id, name: $0.name) },
                onCreate: { name in
                    // Open the new Collection with its Skill picker: the next step is always adding Skills.
                    if let record = createCollection(name: name) {
                        memberPickerCollectionID = record.id
                        selectedFilter = .collection(record.id, name: record.name)
                    }
                },
                onToggleAgent: { collection, agentID, mount in
                    requestSetMounted(collection: collection, agentID: agentID, mount: mount)
                },
                onReapply: { collection, agentID in
                    requestSetMounted(collection: collection, agentID: agentID, mount: true)
                },
                onRename: { collection, name in renameCollection(collection, to: name) },
                onDelete: { collection, unmountFirst in
                    requestCollectionDeletion(collection, unmountFirst: unmountFirst)
                }
            )
        } else if selectedFilter == .discover {
            DiscoverView(
                category: store.discoverCategory,
                skills: resolvedDiscoverSkills,
                totalCount: store.discoverableSkillTotal,
                installedSkills: store.skills,
                isLoading: store.isLoadingDiscover,
                isSyncing: store.isSyncing,
                installingSkillIDs: Set(store.discoverInstallActivities.compactMap { $0.status == .running ? $0.skillID : nil }),
                selectedSkillID: $selectedDiscoverSkillID,
                onSelectCategory: { category in await store.setDiscoverCategory(category) },
                onSearch: { query in try await store.searchDiscoverableSkillsDirectory(query: query) },
                onLoadDetail: { entry in await store.loadDiscoverSkillDetail(entry) },
                onTry: { entry in
                    await store.loadDiscoverSkillDetail(entry)
                    pendingDiscoverTrySkill = store.discoverableSkillDetails[entry.id] ?? entry
                },
                onInstall: { entry in await store.installDiscoverSkill(entry) },
                onUninstall: { entry in requestDiscoverSkillDeletion(entry) },
                onRefresh: { await store.refreshDiscoverableSkillsDirectory() },
                onTranslateLoaded: { await store.translateDescriptions(using: locale, scope: .loadedDiscoverDetails) }
            )
        } else if selectedFilter == .project {
            ProjectSkillsView(
                projectURL: store.currentProjectURL,
                skills: store.projectSkills,
                isLoading: store.isLoadingProject,
                selectedSkill: $selectedSkill,
                onPromote: { skill in await store.promoteSkill(skill) },
                projectBindings: currentProjectBindingPresentations,
                onOpenProject: { projectPickerPurpose = .scan },
                onOpenCollectionList: { selectedFilter = .controlCenter },
                onOpenCollection: openCollection,
                onReapplyProjectBinding: reapplyProjectBinding,
                onUnbindProject: unbindProjectBinding,
                onChangeProjectGitExclude: changeProjectGitExclude,
                onChooseProjectAgain: chooseProjectAgain,
                onRetryProjectBinding: { _ in
                    refreshProjectBindingOverview(reportError: true)
                },
                onOpenPrivacySecurity: openPrivacySecurity
            )
        } else if selectedFilter == .agentDocs {
            AgentDocsView(
                projectURL: store.currentProjectURL,
                docs: store.agentDocs,
                statuses: store.agentDocsStatus,
                isLoading: store.isLoadingAgentDocs,
                isSyncing: store.isSyncingAgentDocs,
                selectedDoc: $selectedAgentDoc,
                onRefresh: { await store.loadAgentDocs() },
                onSync: { await store.syncAgentDocs() },
                onNew: { isNewAgentDocPresented = true },
                onTargets: { isAgentDocTargetsPresented = true },
                onOpen: { doc in store.openDocInEditor(doc) }
            )
        } else if selectedFilter == .conflicts {
            ConflictsView(
                conflicts: store.conflicts,
                selectedConflict: $selectedConflict
            )
        } else if case .collection(let id, _) = selectedFilter,
                  let collection = collectionRecords.first(where: { $0.id == id }) {
            CollectionDetailView(
                collection: collection,
                skills: store.skills,
                detectedAgents: detectedAgents,
                statusFor: { store.mountStatus(collectionID: id, agentID: $0) },
                reportFor: { store.mountReport(collectionID: id, agentID: $0) },
                isNativeRouteFor: { usesNativeRoute(collection: collection, agentID: $0) },
                projectBindings: projectBindingPresentations.filter {
                    $0.collectionID == collection.id
                },
                selectedSkill: $selectedSkill,
                opensMemberPicker: memberPickerCollectionID == collection.id,
                onMemberPickerOpened: { memberPickerCollectionID = nil },
                onRename: { name in renameCollection(collection, to: name) },
                onDelete: { requestCollectionDeletion(collection, unmountFirst: true) },
                onToggleAgent: { agentID, mount in
                    requestSetMounted(collection: collection, agentID: agentID, mount: mount)
                },
                onReapply: { agentID in
                    requestSetMounted(collection: collection, agentID: agentID, mount: true)
                },
                onAddMembers: { ids in
                    requestCollectionMemberChange(
                        collection,
                        desiredMemberSkillIDs: collection.memberSkillIDs
                            + ids.filter { !collection.memberSkillIDs.contains($0) }
                    )
                },
                onRemoveMember: { skill in
                    requestCollectionMemberChange(
                        collection,
                        desiredMemberSkillIDs: collection.memberSkillIDs.filter {
                            !CollectionSupport.memberID(
                                $0,
                                matches: skill,
                                skills: store.skills
                            )
                        }
                    )
                },
                onInstall: { skill in
                    guard !usesUIStateMatrixFixture else { return }
                    await store.installSkill(skill)
                },
                onUninstall: { skill in
                    guard !usesUIStateMatrixFixture else { return }
                    requestSkillDeletion(skill, useTrash: false)
                },
                onMoveToTrash: { skill in
                    guard !usesUIStateMatrixFixture else { return }
                    requestSkillDeletion(skill, useTrash: true)
                },
                onToggleStar: { skill in toggleStar(for: skill) },
                onBindToProject: {
                    projectPickerPurpose = .bind(collectionID: collection.id)
                },
                onReapplyProjectBinding: reapplyProjectBinding,
                onUnbindProject: unbindProjectBinding,
                onChangeProjectGitExclude: changeProjectGitExclude,
                onChooseProjectAgain: chooseProjectAgain,
                onRetryProjectBinding: { _ in
                    refreshProjectBindingOverview(reportError: true)
                },
                onOpenPrivacySecurity: openPrivacySecurity
            )
        } else if case .agent(let name) = selectedFilter {
            AgentHomeView(
                agentName: name,
                skills: store.skills,
                conflicts: store.conflicts,
                selectedSkill: $selectedSkill,
                onInstall: { skill in await store.installSkill(skill) },
                onUninstall: { skill in requestSkillDeletion(skill, useTrash: false) },
                onMoveToTrash: { skill in requestSkillDeletion(skill, useTrash: true) },
                onToggleStar: { skill in toggleStar(for: skill) },
                onShowConflicts: { selectedFilter = .conflicts }
            )
        } else {
            SkillListView(
                skills: store.skills,
                filter: selectedFilter,
                selectedSkill: $selectedSkill,
                onInstall: { skill in await store.installSkill(skill) },
                onUninstall: { skill in requestSkillDeletion(skill, useTrash: false) },
                onMoveToTrash: { skill in requestSkillDeletion(skill, useTrash: true) },
                onToggleStar: { skill in toggleStar(for: skill) },
                onAddToCollection: { skill in pendingCollectionAdd = CollectionAddRequest(skills: [skill]) },
                onAddSelectionToCollection: { skills in pendingCollectionAdd = CollectionAddRequest(skills: skills) }
            )
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        if selectedFilter == .discover {
            DiscoverDetailView(
                entry: selectedDiscoverSkill,
                isInstalled: selectedDiscoverSkill.map { entry in
                    DiscoverLibraryMatcher.isInstalled(entry: entry, in: store.skills)
                } ?? false,
                removalNeedsPreview: {
                    guard let entry = selectedDiscoverSkill,
                          case .installed(let skill) = DiscoverLibraryMatcher.match(entry: entry, in: store.skills)
                    else { return false }
                    return skillDeletionNeedsPreview(skill)
                },
                isInstalling: selectedDiscoverSkill.map { store.isInstallingDiscoverSkill($0) } ?? false,
                installActivities: store.orderedDiscoverInstallActivities(prioritizing: selectedDiscoverSkillID),
                isTranslatingDescriptions: store.isTranslatingDescriptions,
                onLoadDetail: { entry in await store.loadDiscoverSkillDetail(entry) },
                onTry: { entry in
                    await store.loadDiscoverSkillDetail(entry)
                    pendingDiscoverTrySkill = store.discoverableSkillDetails[entry.id] ?? entry
                },
                onInstall: { entry in await store.installDiscoverSkill(entry) },
                onUninstall: { entry in requestDiscoverSkillDeletion(entry) },
                onTranslate: { entry in await store.translateDescriptions(using: locale, scope: .discoverSkill(id: entry.id)) }
            )
        } else if selectedFilter == .agentDocs {
            AgentDocDetailView(doc: selectedAgentDoc)
        } else if selectedFilter == .conflicts {
            ConflictsDetailView(conflict: selectedConflict)
        } else {
            SkillDetailView(
                skill: currentSelectedSkill,
                isTranslatingDescription: store.isTranslatingDescriptions,
                onToggleStar: {
                    guard let skill = currentSelectedSkill else { return }
                    toggleStar(for: skill)
                },
                onPromote: { skill in
                    guard !usesUIStateMatrixFixture else { return }
                    await store.promoteSkill(skill)
                },
                onInstallToAgent: { skill, agentIDs in
                    guard !usesUIStateMatrixFixture else { return }
                    await store.installSkillToAgents(skill, agentIDs: agentIDs)
                },
                onUpdate: { skill in
                    guard !usesUIStateMatrixFixture else { return }
                    await store.updateSkill(skill)
                },
                onTranslate: { skill in
                    guard !usesUIStateMatrixFixture else { return }
                    let scope: DescriptionTranslationScope
                    if case .projectLocal = skill.source {
                        scope = .projectSkill(id: skill.id)
                    } else {
                        scope = .skill(id: skill.id)
                    }
                    await store.translateDescriptions(using: locale, scope: scope)
                },
                onImportToLibrary: usesUIStateMatrixFixture ? nil : { skill in
                    pendingImport = ImportRequest(preselected: [skill.persistenceID])
                },
                usage: currentSelectedSkill.map(skillUsage) ?? .empty,
                onOpenCollection: { id in
                    if let record = collectionRecords.first(where: { $0.id == id }) {
                        selectedFilter = .collection(id, name: record.name)
                    }
                },
                onAddToCollection: { skill in pendingCollectionAdd = CollectionAddRequest(skills: [skill]) },
                onRemove: usesUIStateMatrixFixture ? nil : { skill in
                    if skillDeletionNeedsPreview(skill) {
                        requestSkillDeletion(skill, useTrash: skill.canMoveToTrash)
                    } else {
                        pendingDetailRemoval = skill
                    }
                }
            )
            .alert(
                pendingDetailRemoval?.removalConfirmationTitle ?? "",
                isPresented: Binding(
                    get: { pendingDetailRemoval != nil },
                    set: { if !$0 { pendingDetailRemoval = nil } }
                ),
                presenting: pendingDetailRemoval
            ) { skill in
                Button("Cancel", role: .cancel) {}
                Button(skill.canMoveToTrash ? String(localized: "Move to Trash") : skill.removalTitle, role: .destructive) {
                    requestSkillDeletion(skill, useTrash: skill.canMoveToTrash)
                }
            } message: { skill in
                Text(skill.removalConfirmationMessage)
            }
        }
    }

    // MARK: - Collections

    private func handleProjectPickerResult(_ result: Result<URL, Error>) {
        guard let purpose = projectPickerPurpose ?? closedProjectPickerPurpose else { return }
        projectPickerPurpose = nil
        closedProjectPickerPurpose = nil
        switch result {
        case let .success(url):
            switch purpose {
            case .scan:
                Task { await store.openProject(url: url) }
            case let .bind(collectionID):
                prepareProjectBinding(collectionID: collectionID, projectURL: url)
            case let .reauthorize(projectID):
                reauthorizeProject(projectID: projectID, selectedURL: url)
            }
        case let .failure(error):
            if (error as? CocoaError)?.code != .userCancelled {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func prepareProjectBinding(collectionID: UUID, projectURL: URL) {
        do {
            guard let collection = collectionRecords.first(where: { $0.id == collectionID })
            else { throw ProjectBindingExecutionError.collectionNotFound(collectionID) }
            guard !CollectionSupport.resolveMemberIDs(
                collection.memberSkillIDs,
                skills: store.skills
            ).members.isEmpty else {
                throw ProjectBindingUIError(
                    message: String(localized: "Add Skills before binding this Collection to a Project.")
                )
            }

            let compatibility = try projectBindingCompatibility()
            let selectedSnapshot: BoundProjectSnapshot
            switch BoundProjectSupport.inspectNewRoot(at: projectURL) {
            case let .success(snapshot):
                selectedSnapshot = snapshot
            case let .failure(issue):
                if projectBindingValidationFailureRoute(issue) == .accessRecovery {
                    pendingProjectBindingAccessRecovery = PendingProjectBindingAccessRecovery(
                        collectionID: collectionID,
                        projectURL: projectURL
                    )
                    return
                }
                throw ProjectBindingUIError(message: projectBindingIssueText(issue))
            }

            let existingProject = boundProjectRecords.first {
                $0.volumeIdentifier == selectedSnapshot.volumeIdentifier
                    && $0.fileResourceIdentifier == selectedSnapshot.fileResourceIdentifier
            }
            let projectID: UUID
            let proposedProject: ProposedBoundProject?
            let manageGitExclude: Bool
            if let existingProject {
                switch BoundProjectSupport.validate(
                    existingProject,
                    otherProjects: boundProjectRecords
                ) {
                case .success:
                    break
                case let .failure(issue)
                    where projectBindingValidationFailureRoute(issue) == .accessRecovery:
                    pendingProjectBindingAccessRecovery = PendingProjectBindingAccessRecovery(
                        collectionID: collectionID,
                        projectURL: projectURL
                    )
                    return
                case .failure:
                    throw ProjectBindingUIError(
                        message: String(localized: "The existing Project Binding could not be revalidated.")
                    )
                }
                guard !projectBindingRecords.contains(where: {
                    $0.projectID == existingProject.id && $0.collectionID == collection.id
                }) else {
                    throw ProjectBindingUIError(
                        message: String(localized: "This Collection is already bound to the selected Project.")
                    )
                }
                projectID = existingProject.id
                proposedProject = nil
                manageGitExclude = existingProject.manageGitExclude
            } else {
                switch BoundProjectSupport.inspectNewRoot(
                    at: projectURL,
                    existingProjects: boundProjectRecords
                ) {
                case let .success(snapshot):
                    let proposal = ProposedBoundProject(
                        snapshot: snapshot,
                        manageGitExclude: false
                    )
                    projectID = proposal.id
                    proposedProject = proposal
                    manageGitExclude = false
                case let .failure(issue):
                    if projectBindingValidationFailureRoute(issue) == .accessRecovery {
                        pendingProjectBindingAccessRecovery = PendingProjectBindingAccessRecovery(
                            collectionID: collectionID,
                            projectURL: projectURL
                        )
                        return
                    }
                    throw ProjectBindingUIError(message: projectBindingIssueText(issue))
                }
            }

            let destinations = compatibility.stableProjectDestinations(
                projectURL: projectURL
            )
            guard !destinations.isEmpty else {
                throw ProjectBindingUIError(
                    message: String(localized: "No Stable Reader Destination is currently qualified.")
                )
            }
            let detector = ReaderAssessmentService()
            var detectedVersions: [String: InstalledReaderVersion] = [:]
            let options = destinations.map { destination in
                let surfaceSummaries = destination.readerSurfaceIDs.sorted().map { surfaceID in
                    let installed: InstalledReaderVersion
                    if let existing = detectedVersions[surfaceID] {
                        installed = existing
                    } else {
                        let detected = (try? detector.detectInstalledVersion(surfaceID: surfaceID))
                            ?? .versionUnknown(rawOutput: nil)
                        detectedVersions[surfaceID] = detected
                        installed = detected
                    }
                    guard let edge = compatibility.stableEdges.first(where: {
                        $0.surfaceID == surfaceID
                            && $0.destinationID == destination.definition.id
                    }) else { return surfaceID }
                    let assessment = compatibility.versionAssessment(
                        for: edge,
                        installedVersion: installed
                    )
                    readerVersionAssessments[surfaceID] = assessment
                    return readerVersionText(surfaceID: surfaceID, assessment: assessment)
                }
                return ProjectBindingDestinationOption(
                    id: destination.definition.id,
                    path: projectRelativeDestinationLabel(destination.definition),
                    readerSummary: surfaceSummaries.joined(separator: " · ")
                )
            }
            // Native config destinations, only for agents switched to native (Task 9).
            let nativeOptions = NativeProjectDestination.offeredHarnessIDs(modelContext: modelContext).map { harnessID in
                ProjectBindingDestinationOption(
                    id: NativeProjectDestination.id(harnessID: harnessID),
                    path: String.localizedStringWithFormat(
                        String(localized: "%@ project config"),
                        AgentRegistry.agent(id: harnessID)?.displayName ?? harnessID
                    ),
                    readerSummary: String(localized: "Loads the Collection from the Skills Manager library. No links.")
                )
            }
            let existingBindings = projectBindingRecords.filter { $0.projectID == projectID }
            let intentID = UUID()
            pendingProjectBindingSetup = PendingProjectBindingSetup(
                id: intentID,
                collectionID: collection.id,
                projectID: projectID,
                proposedProject: proposedProject,
                draft: ProjectBindingDraft(
                    id: intentID,
                    collectionName: collection.name,
                    projectName: URL(fileURLWithPath: selectedSnapshot.locatorPath)
                        .lastPathComponent,
                    projectPath: selectedSnapshot.locatorPath,
                    destinations: options + nativeOptions,
                    allowsGitExcludeChoice: existingBindings.isEmpty,
                    initialGitExcludeEnabled: manageGitExclude
                ),
                initialPreview: nil
            )
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func buildProjectBindingPreview(
        _ setup: PendingProjectBindingSetup,
        destinationIDs: [String],
        manageGitExclude: Bool
    ) throws -> ProjectBindingConfirmationPreview {
        guard collectionRecords.contains(where: { $0.id == setup.collectionID }) else {
            throw ProjectBindingExecutionError.collectionNotFound(setup.collectionID)
        }
        let intent = ProjectBindingIntentSnapshot(
            id: setup.id,
            projectID: setup.projectID,
            collectionID: setup.collectionID,
            destinationIDs: destinationIDs
        )
        let compatibility = try projectBindingCompatibility()
        if let proposed = setup.proposedProject {
            return try ProjectBindingService.bindingConfirmationPreview(
                intent: intent,
                proposedProject: ProposedBoundProject(
                    id: proposed.id,
                    snapshot: proposed.snapshot,
                    manageGitExclude: manageGitExclude
                ),
                modelContext: modelContext,
                skills: store.skills,
                compatibility: compatibility
            )
        }
        return try ProjectBindingService.bindingConfirmationPreview(
            intent: intent,
            modelContext: modelContext,
            skills: store.skills,
            compatibility: compatibility,
            manageGitExclude: setup.draft.allowsGitExcludeChoice
                ? manageGitExclude
                : nil
        )
    }

    /// Each harness's one-time preparation (Claude Code's marketplace registration) runs off the
    /// main actor first, so the synchronous Project Binding execute finds nothing to prepare.
    private func prepareNativeHarnesses(_ operations: [ProjectNativeConfigOperation]) async -> String? {
        let harnessIDs = Set(operations.filter { $0.action == .enable && !$0.isBlocked }.map(\.harnessID))
        for harnessID in harnessIDs.sorted() {
            guard let adapter = NativeCollectionService.liveAdapter(harnessID: harnessID),
                  !adapter.preparationPreview().isEmpty
            else { continue }
            do {
                _ = try await Task.detached { try adapter.prepare() }.value
            } catch {
                return error.localizedDescription
            }
        }
        return nil
    }

    private func confirmProjectBinding(_ preview: ProjectBindingConfirmationPreview) {
        guard !usesUIStateMatrixFixture else {
            pendingProjectBindingSetup = nil
            return
        }
        Task { @MainActor in
            if let failure = await prepareNativeHarnesses(preview.changeSet.configOperations) {
                store.errorMessage = failure
                return
            }
            runProjectBinding(preview)
        }
    }

    private func runProjectBinding(_ preview: ProjectBindingConfirmationPreview) {
        do {
            let report = try ProjectBindingService.confirmBindingAndExecute(
                preview,
                modelContext: modelContext,
                skills: { store.skills },
                compatibility: try projectBindingCompatibility()
            )
            pendingProjectBindingSetup = nil
            refreshProjectBindingOverview()
            if ProjectBindingService.lifecycleExecutionNeedsAttention(report) {
                store.errorMessage = String(localized: "The Project Binding was saved, but some items need attention. Review its Link state and Reader outcome.")
            }
            showNativeConfigOutcome(report)
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    /// Config operations that did not apply cleanly: skipped, failed, or applied with a failed
    /// follow-up command. Added to whatever message the caller already set.
    private func showNativeConfigOutcome(_ report: ProjectBindingExecutionReport?) {
        let lines = (report?.configResults ?? []).flatMap { result -> [String] in
            let harness = AgentRegistry.agent(id: result.operation.harnessID)?.displayName ?? result.operation.harnessID
            let subject = "\(harness), \(result.operation.collectionName)"
            switch result.outcome {
            case let .applied(warnings): return warnings.map { "\(subject): \($0)" }
            case let .skipped(reason): return [String(localized: "\(subject): skipped. \(reason)")]
            case let .failed(message): return [String(localized: "\(subject): failed. \(message)")]
            }
        }
        guard !lines.isEmpty else { return }
        store.errorMessage = ([store.errorMessage].compactMap { $0 } + lines).joined(separator: "\n")
    }

    private func openCollection(_ collectionID: UUID) {
        guard let collection = collectionRecords.first(where: { $0.id == collectionID })
        else { return }
        selectedFilter = .collection(collection.id, name: collection.name)
    }

    private func unbindProjectBinding(_ presentation: ProjectBindingPresentation) {
        guard let binding = projectBindingRecords.first(where: { $0.id == presentation.id })
        else { return }
        prepareBindingRemoval(binding)
    }

    private func reapplyProjectBinding(_ presentation: ProjectBindingPresentation) {
        do {
            pendingProjectLifecycle = .reapply(
                try ProjectBindingService.reapplyProjectPreview(
                    projectID: presentation.projectID,
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: try projectBindingCompatibility()
                )
            )
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func changeProjectGitExclude(
        _ presentation: ProjectBindingPresentation,
        enabled: Bool
    ) {
        do {
            pendingProjectGitExclude = PendingProjectGitExclude(
                preview: try ProjectBindingService.gitExcludePolicyPreview(
                    projectID: presentation.projectID,
                    enabled: enabled,
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: try projectBindingCompatibility()
                )
            )
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func confirmProjectGitExclude(_ preview: ProjectGitExcludePolicyPreview) {
        do {
            let result = ProjectBindingService.confirmGitExcludePolicyChange(
                preview,
                modelContext: modelContext,
                skills: store.skills,
                compatibility: try projectBindingCompatibility()
            )
            switch result {
            case .applied:
                pendingProjectGitExclude = nil
                refreshProjectBindingOverview()
            case let .skipped(state):
                store.errorMessage = String.localizedStringWithFormat(
                    String(localized: "Git exclusion change was skipped: %@"),
                    gitExcludeStateText(state)
                )
            case let .failed(message):
                store.errorMessage = message
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func chooseProjectAgain(_ presentation: ProjectBindingPresentation) {
        projectPickerPurpose = .reauthorize(projectID: presentation.projectID)
    }

    private func reauthorizeProject(projectID: UUID, selectedURL: URL) {
        do {
            guard let record = boundProjectRecords.first(where: { $0.id == projectID }) else {
                throw ProjectBindingExecutionError.projectNotFound(projectID)
            }
            let selected = try BoundProjectSupport.inspectNewRoot(at: selectedURL).get()
            guard selected.volumeIdentifier == record.volumeIdentifier,
                  selected.fileResourceIdentifier == record.fileResourceIdentifier
            else {
                throw ProjectBindingUIError(
                    message: String(localized: "The selected folder is not the bound Project. Unbind or Forget the old Binding before creating a new one.")
                )
            }
            guard case .success = BoundProjectSupport.validate(
                record,
                otherProjects: boundProjectRecords
            ) else {
                throw ProjectBindingUIError(
                    message: String(localized: "Skills Manager still cannot access the bound Project.")
                )
            }
            refreshProjectBindingOverview(reportError: true)
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func openPrivacySecurity() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func refreshProjectBindingOverview(reportError: Bool = false) {
        guard !usesUIStateMatrixFixture else { return }
        do {
            let compatibility = try projectBindingCompatibility()
            projectBindingChangeSet = try ProjectBindingService.currentBindingChangeSet(
                modelContext: modelContext,
                skills: store.skills,
                compatibility: compatibility
            )
            var assessments: [String: ReaderVersionAssessment] = [:]
            let detector = ReaderAssessmentService()
            for edge in compatibility.stableEdges {
                guard assessments[edge.surfaceID] == nil else { continue }
                let installed = (try? detector.detectInstalledVersion(surfaceID: edge.surfaceID))
                    ?? .versionUnknown(rawOutput: nil)
                assessments[edge.surfaceID] = compatibility.versionAssessment(
                    for: edge,
                    installedVersion: installed
                )
            }
            readerVersionAssessments = assessments
        } catch {
            projectBindingChangeSet = nil
            if reportError { store.errorMessage = error.localizedDescription }
        }
    }

    private func projectRelativeDestinationLabel(
        _ destination: SkillDestinationDefinition
    ) -> String {
        switch destination.location {
        case let .projectRelative(path): path
        case let .homeRelative(path): "~/\(path)"
        }
    }

    private func readerVersionText(
        surfaceID: String,
        assessment: ReaderVersionAssessment
    ) -> String {
        switch assessment {
        case let .validated(version):
            String.localizedStringWithFormat(
                String(localized: "%1$@ · validated %2$@"),
                surfaceID,
                String(describing: version)
            )
        case let .allowedNotRevalidated(version):
            String.localizedStringWithFormat(
                String(localized: "%1$@ · %2$@, not revalidated"),
                surfaceID,
                String(describing: version)
            )
        case let .unsupported(installed, minimum):
            String.localizedStringWithFormat(
                String(localized: "%1$@ · %2$@, requires %3$@"),
                surfaceID,
                String(describing: installed),
                String(describing: minimum)
            )
        case .versionUnknown:
            String.localizedStringWithFormat(
                String(localized: "%@ · version not verified"),
                surfaceID
            )
        case .notInstalled:
            String.localizedStringWithFormat(
                String(localized: "%@ · not installed"),
                surfaceID
            )
        }
    }

    private func projectBindingCompatibility() throws -> ProjectBindingCompatibility {
        try ProjectBindingCompatibility.loadBundled()
    }

    private func requestCollectionMemberChange(
        _ collection: CollectionRecord,
        desiredMemberSkillIDs: [String]
    ) {
        guard !usesUIStateMatrixFixture else {
            collection.memberSkillIDs = desiredMemberSkillIDs
            refreshCollectionMountStatuses()
            return
        }
        do {
            let compatibility = try projectBindingCompatibility()
            let preview = try ProjectBindingService.collectionMemberChangePreview(
                collectionID: collection.id,
                desiredMemberSkillIDs: desiredMemberSkillIDs,
                modelContext: modelContext,
                skills: store.skills,
                compatibility: compatibility
            )
            if preview.affectedProjectIDs.isEmpty {
                _ = try ProjectBindingService.confirmCollectionMemberChange(
                    preview,
                    choice: .later,
                    modelContext: modelContext,
                    skills: { store.skills },
                    compatibility: compatibility
                )
                refreshCollectionMountStatuses()
                reapplyLinkMounts(
                    collectionID: collection.id,
                    previousMemberSkillIDs: preview.expectedMemberSkillIDs
                )
            } else {
                pendingProjectLifecycle = .members(
                    collectionName: collection.name,
                    preview
                )
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func skillUsage(_ skill: Skill) -> SkillUsage {
        let ids = Set([skill.persistenceID, skill.id] + [skill.legacyPersistenceID].compactMap { $0 })
        let collections = collectionRecords.filter { !ids.isDisjoint(with: $0.memberSkillIDs) }
        let collectionIDs = Set(collections.map(\.id))
        let agentNames = Set(collections.flatMap(\.mountedAgentIDs))
            .map { AgentRegistry.agent(id: $0)?.displayName ?? $0 }
        let projectNames = Set(projectBindingPresentations
            .filter { collectionIDs.contains($0.collectionID) }
            .map(\.projectName))
        return SkillUsage(
            collections: collections.map { .init(id: $0.id, name: $0.name) },
            agentNames: agentNames.sorted(),
            projectNames: projectNames.sorted()
        )
    }

    private func renameCollection(_ collection: CollectionRecord, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { collection.name = trimmed }
    }

    private func mountedAgentNames(_ agentIDs: [String]) -> String {
        agentIDs.map { AgentRegistry.agent(id: $0)?.displayName ?? $0 }.joined(separator: ", ")
    }

    private func requestCollectionDeletion(
        _ collection: CollectionRecord,
        unmountFirst: Bool
    ) {
        guard !usesUIStateMatrixFixture else {
            modelContext.delete(collection)
            return
        }
        do {
            let preview = try ProjectBindingService.collectionDeletionPreview(
                collectionID: collection.id,
                modelContext: modelContext,
                skills: store.skills,
                compatibility: try projectBindingCompatibility()
            )
            pendingProjectLifecycle = .deleteCollection(
                collectionName: collection.name,
                preview: preview,
                unmountFirst: unmountFirst
            )
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func requestDiscoverSkillDeletion(_ entry: DiscoverSkill) {
        guard case let .installed(skill) = DiscoverLibraryMatcher.match(
            entry: entry,
            in: store.skills
        ) else { return }
        requestSkillDeletion(skill, useTrash: false)
    }

    private func requestSkillDeletion(_ skill: Skill, useTrash: Bool) {
        guard !usesUIStateMatrixFixture else { return }
        queuedSkillDeletions.append(QueuedSkillDeletion(
            skill: skill,
            useTrash: useTrash
        ))
        presentNextQueuedSkillDeletion()
    }

    /// True when deleting the Skill touches a Collection, a bound project or a ledger entry,
    /// so the cleanup preview opens and confirms on its own.
    private func skillDeletionNeedsPreview(_ skill: Skill) -> Bool {
        guard !usesUIStateMatrixFixture,
              let compatibility = try? projectBindingCompatibility(),
              let preview = try? ProjectBindingService.librarySkillDeletionPreview(
                  skill: skill,
                  modelContext: modelContext,
                  skills: store.skills,
                  compatibility: compatibility
              )
        else { return false }
        return !(preview.affectedCollectionIDs.isEmpty
            && preview.affectedProjectIDs.isEmpty
            && preview.affectedLedgers.isEmpty)
    }

    private func presentNextQueuedSkillDeletion() {
        guard !isProcessingQueuedSkillDeletion,
              pendingProjectLifecycle == nil,
              !queuedSkillDeletions.isEmpty
        else { return }
        isProcessingQueuedSkillDeletion = true
        let request = queuedSkillDeletions.removeFirst()
        do {
            let preview = try ProjectBindingService.librarySkillDeletionPreview(
                skill: request.skill,
                modelContext: modelContext,
                skills: store.skills,
                compatibility: try projectBindingCompatibility()
            )
            if preview.affectedCollectionIDs.isEmpty
                && preview.affectedProjectIDs.isEmpty
                && preview.affectedLedgers.isEmpty {
                Task { @MainActor in
                    do {
                        try await removeSkillAfterLifecycleThrowing(
                            request.skill,
                            useTrash: request.useTrash
                        )
                    } catch {
                        store.errorMessage = error.localizedDescription
                    }
                    isProcessingQueuedSkillDeletion = false
                    presentNextQueuedSkillDeletion()
                }
            } else {
                pendingProjectLifecycle = .deleteSkill(
                    skill: request.skill,
                    preview: preview,
                    useTrash: request.useTrash
                )
            }
        } catch {
            store.errorMessage = error.localizedDescription
            isProcessingQueuedSkillDeletion = false
            presentNextQueuedSkillDeletion()
        }
    }

    private func prepareReapplyAll() {
        do {
            pendingProjectLifecycle = .reapply(try ProjectBindingService.reapplyAllPreview(
                modelContext: modelContext,
                skills: store.skills,
                compatibility: try projectBindingCompatibility()
            ))
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func prepareCleanStaleLinks() {
        do {
            pendingProjectLifecycle = .cleanStale(
                try ProjectBindingService.cleanStaleLinksPreview(
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: try projectBindingCompatibility()
                )
            )
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    /// After members change, bring agents that load this Collection through links up to date:
    /// remove links for dropped members that nothing else protects, then mount current members.
    /// Native agents read the materialized Collection directly.
    private func reapplyLinkMounts(collectionID: UUID, previousMemberSkillIDs: [String]) {
        guard let collection = collectionRecords.first(where: { $0.id == collectionID }) else { return }
        let linkMountedAgents = collection.mountedAgentIDs.filter {
            !usesNativeRoute(collection: collection, agentID: $0)
        }
        guard !linkMountedAgents.isEmpty else { return }

        let previousMembers = CollectionSupport.resolveMemberIDs(previousMemberSkillIDs, skills: store.skills).members
        let currentResolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: store.skills)
        let currentIDs = Set(currentResolution.members.map(\.persistenceID))
        let hasRemovedMembers = previousMembers.contains { !currentIDs.contains($0.persistenceID) }

        var didUnmountRemoved = false
        if hasRemovedMembers {
            do {
                let protectedProjectPaths = try ProjectBindingService.protectedProjectLinkPaths(
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: try projectBindingCompatibility()
                )
                let nativeEdges = NativeCollectionService.nativeEdges(modelContext: modelContext)
                for agentID in linkMountedAgents {
                    guard let definition = AgentRegistry.agent(id: agentID) else { continue }
                    let dir = AgentRegistry.resolvedSkillsDir(for: definition)
                    let unmountable = CollectionSupport.unmountableRemovedMembers(
                        previousMemberSkillIDs: previousMemberSkillIDs,
                        currentMemberSkillIDs: collection.memberSkillIDs,
                        agentID: agentID,
                        agentSkillsDir: dir,
                        collections: collectionRecords,
                        skills: store.skills,
                        protectedProjectLinkPaths: protectedProjectPaths,
                        nativeEdges: nativeEdges
                    )
                    if !unmountable.isEmpty {
                        let report = ActivationService.unmount(skills: unmountable, agentSkillsDir: dir)
                        didUnmountRemoved = didUnmountRemoved || !report.changed.isEmpty
                    }
                }
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }

        for agentID in linkMountedAgents {
            requestSetMounted(collection: collection, agentID: agentID, mount: true)
        }

        if didUnmountRemoved && currentResolution.members.isEmpty {
            Task {
                await store.reloadSkills()
                reconcileCollectionMemberIDs()
                refreshCollectionMountStatuses()
            }
        }
    }

    private func applyMemberChange(
        _ preview: ProjectCollectionMemberChangePreview,
        choice: ProjectCollectionMemberChangeChoice
    ) {
        do {
            let result = try ProjectBindingService.confirmCollectionMemberChange(
                preview,
                choice: choice,
                modelContext: modelContext,
                skills: { store.skills },
                compatibility: try projectBindingCompatibility()
            )
            pendingProjectLifecycle = nil
            refreshCollectionMountStatuses()
            refreshProjectBindingOverview()
            reapplyLinkMounts(
                collectionID: preview.collectionID,
                previousMemberSkillIDs: preview.expectedMemberSkillIDs
            )
            if let report = result.executionReport,
               ProjectBindingService.lifecycleExecutionNeedsAttention(report) {
                store.errorMessage = String(localized: "The member change was saved, but some Project links still need Reapply.")
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    /// The user-level config entries a delete removes first, from the ledger.
    private func nativeDeletionText(collectionID: UUID) -> String {
        let rows = ((try? modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>())) ?? [])
            .filter { $0.collectionID == collectionID && $0.scope == NativeConfigScope.global.storageName }
        guard !rows.isEmpty else { return "" }
        let lines = rows.map { row in
            let agent = AgentRegistry.agent(id: row.harnessID)?.displayName ?? row.harnessID
            return String(localized: "\(agent): remove \(row.keyPath.joined(separator: ".")) = \(row.writtenValue) from \(row.filePath)")
        }.sorted()
        return "\n\n" + String(localized: "It is first turned off where it loads natively:") + "\n" + lines.joined(separator: "\n")
    }

    /// Native edges go first, each through a fresh plan, so a delete never strands a config
    /// entry. Then the deletion continues only if its own preview is unchanged.
    private func disableNativeThenDelete(
        _ preview: ProjectCollectionDeletionPreview,
        harnessIDs: [String],
        unmountFirst: Bool,
        forceForget: Bool
    ) {
        Task { @MainActor in
            do {
                guard let collection = collectionRecords.first(where: { $0.id == preview.collectionID }) else { return }
                let resolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: store.skills)
                for harnessID in harnessIDs {
                    guard let service = NativeCollectionService.live(harnessID: harnessID, modelContext: modelContext) else { continue }
                    let disable = try service.preview(
                        .disable, collection: collection, members: resolution.members,
                        missingMemberIDs: resolution.missingIDs, allCollections: collectionRecords)
                    guard !disable.isBlocked else {
                        let reason = disable.change?.refusal.map(ProjectNativeConfigPlanner.describe) ?? String(localized: "Blocked")
                        let agent = AgentRegistry.agent(id: harnessID)?.displayName ?? harnessID
                        guard forceForget else {
                            store.errorMessage = String(localized: "\(collection.name) could not be turned off in \(agent): \(reason) The Collection was kept. Use Delete Anyway to forget the entry and leave it in the file.")
                            return
                        }
                        // Force Forget (plan §2): drop the rows, touch no file, name what is left.
                        let rows = try modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>()).filter {
                            $0.collectionID == collection.id && $0.harnessID == harnessID
                                && $0.scope == NativeConfigScope.global.storageName
                        }
                        let left = rows.map { String(localized: "\($0.keyPath.joined(separator: ".")) in \($0.filePath)") }
                        rows.forEach(modelContext.delete)
                        collection.mountedAgentIDs.removeAll { $0 == harnessID }
                        try modelContext.save()
                        store.errorMessage = String(localized: "Left in \(agent)'s config, no longer managed: \(left.joined(separator: ", ")). \(reason)")
                        continue
                    }
                    let result = try await service.apply(disable, collection: collection, members: resolution.members)
                    if !result.warnings.isEmpty { store.errorMessage = result.warnings.joined(separator: "\n") }
                }
                let fresh = try ProjectBindingService.collectionDeletionPreview(
                    collectionID: preview.collectionID,
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: try projectBindingCompatibility()
                )
                guard fresh.globalMountReaderImpacts == preview.globalMountReaderImpacts,
                      fresh.removal.changeSet.sameEffect(as: preview.removal.changeSet)
                else {
                    refreshCollectionMountStatuses()
                    pendingProjectLifecycle = .deleteCollection(collectionName: fresh.expectedName, preview: fresh, unmountFirst: unmountFirst)
                    store.errorMessage = String(localized: "The Collection is off in native agents now, but its links or Project Bindings changed. Review the fresh preview.")
                    return
                }
                deleteCollection(fresh, unmountFirst: unmountFirst, forceForget: forceForget)
            } catch {
                store.errorMessage = error.localizedDescription
                refreshCollectionMountStatuses()
            }
        }
    }

    private func deleteCollection(
        _ preview: ProjectCollectionDeletionPreview,
        unmountFirst: Bool,
        forceForget: Bool
    ) {
        let nativeHarnessIDs = NativeCollectionService.nativeEdges(modelContext: modelContext)
            .filter { $0.collectionID == preview.collectionID }.map(\.agentID).sorted()
        if !nativeHarnessIDs.isEmpty {
            disableNativeThenDelete(preview, harnessIDs: nativeHarnessIDs, unmountFirst: unmountFirst, forceForget: forceForget)
            return
        }
        do {
            let compatibility = try projectBindingCompatibility()
            var currentPreview = preview
            if unmountFirst {
                let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
                guard let collection = collections.first(where: {
                    $0.id == preview.collectionID
                }) else {
                    throw ProjectBindingExecutionError.collectionNotFound(preview.collectionID)
                }
                guard collection.name == preview.expectedName,
                      collection.memberSkillIDs == preview.expectedMemberSkillIDs,
                      collection.mountedAgentIDs == preview.expectedMountedAgentIDs
                else {
                    throw ProjectBindingExecutionError.collectionChanged(preview.collectionID)
                }
                let freshDeletionPreview = try ProjectBindingService.collectionDeletionPreview(
                    collectionID: collection.id,
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: compatibility
                )
                guard freshDeletionPreview.globalMountReaderImpacts
                        == preview.globalMountReaderImpacts else {
                    throw ProjectBindingExecutionError.bindingSetChanged
                }
                let allUnmounted = collection.mountedAgentIDs.sorted()
                    .map { agentID in
                        setMounted(
                            collection: collection,
                            agentID: agentID,
                            mount: false,
                            expectedReaderImpact: preview.globalMountReaderImpacts.first {
                                $0.agentID == agentID
                            }
                        )
                    }
                    .allSatisfy { $0 }
                guard allUnmounted else {
                    store.errorMessage = String(localized: "Collection links could not all be unmounted. The Collection was kept so you can retry.")
                    return
                }
                currentPreview = try ProjectBindingService.collectionDeletionPreview(
                    collectionID: preview.collectionID,
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: compatibility
                )
                guard currentPreview.removal.bindings == preview.removal.bindings,
                      currentPreview.removal.affectedProjectIDs
                        == preview.removal.affectedProjectIDs,
                      currentPreview.expectedName == preview.expectedName,
                      currentPreview.expectedMemberSkillIDs == preview.expectedMemberSkillIDs
                else {
                    throw ProjectBindingExecutionError.bindingSetChanged
                }
            }
            if forceForget {
                let cleanup = try ProjectBindingService.confirmCollectionDeletion(
                    currentPreview,
                    modelContext: modelContext,
                    skills: { store.skills },
                    compatibility: compatibility
                )
                if cleanup.finalization == .blocked {
                    let remaining = try ProjectBindingService.collectionDeletionPreview(
                        collectionID: currentPreview.collectionID,
                        modelContext: modelContext,
                        skills: store.skills,
                        compatibility: compatibility
                    )
                    try ProjectBindingService.forceForgetBindings(
                        remaining.removal,
                        deletingCollection: remaining,
                        modelContext: modelContext,
                        skills: store.skills,
                        compatibility: compatibility
                    )
                }
            } else {
                let result = try ProjectBindingService.confirmCollectionDeletion(
                    currentPreview,
                    modelContext: modelContext,
                    skills: { store.skills },
                    compatibility: compatibility
                )
                defer { showNativeConfigOutcome(result.executionReport) }
                guard result.finalization == .finalized else {
                    let fresh = try ProjectBindingService.collectionDeletionPreview(
                        collectionID: currentPreview.collectionID,
                        modelContext: modelContext,
                        skills: store.skills,
                        compatibility: compatibility
                    )
                    pendingProjectLifecycle = .deleteCollection(
                        collectionName: fresh.expectedName,
                        preview: fresh,
                        unmountFirst: false
                    )
                    store.errorMessage = String(localized: "Project cleanup is incomplete. The Collection and its Bindings were kept. Retry, or explicitly leave unresolved-link debt.")
                    return
                }
            }
            pendingProjectLifecycle = nil
            selectedFilter = .controlCenter
            refreshCollectionMountStatuses()
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func deleteSkill(
        _ skill: Skill,
        preview: ProjectLibrarySkillDeletionPreview,
        useTrash: Bool,
        allowDebt: Bool
    ) {
        Task { @MainActor in
            do {
                let cleanup = try ProjectBindingService.confirmLibrarySkillProjectCleanup(
                    preview,
                    modelContext: modelContext,
                    skills: { store.skills },
                    compatibility: try projectBindingCompatibility()
                )
                if cleanup.finalization == .blocked && !allowDebt {
                    let fresh = try ProjectBindingService.librarySkillDeletionPreview(
                        skill: skill,
                        modelContext: modelContext,
                        skills: store.skills,
                        compatibility: try projectBindingCompatibility()
                    )
                    pendingProjectLifecycle = .deleteSkill(
                        skill: skill,
                        preview: fresh,
                        useTrash: useTrash
                    )
                    store.errorMessage = String(localized: "Project cleanup is incomplete. The Library Skill and Collection memberships were kept.")
                    return
                }
                let leavesDebt = cleanup.finalization == .blocked
                let changedDebtIDs = try ProjectBindingService.commitLibrarySkillDeletionMembership(
                    preview,
                    leavingUnresolvedLinks: leavesDebt,
                    modelContext: modelContext
                )
                do {
                    try await removeSkillAfterLifecycleThrowing(skill, useTrash: useTrash)
                } catch {
                    let operationError = error
                    let sourceStillExists = skillRemovalSourceStillExists(
                        skill,
                        useTrash: useTrash
                    )
                    if sourceStillExists {
                        do {
                            try ProjectBindingService.restoreLibrarySkillDeletionMembership(
                                preview,
                                restoringLedgerIDs: changedDebtIDs,
                                modelContext: modelContext
                            )
                        } catch {
                            throw ProjectLifecycleCompensationError(
                                operationError: operationError,
                                compensationError: error
                            )
                        }
                        throw ProjectLifecycleRemovalError(operationError: operationError)
                    }
                    throw operationError
                }
                pendingProjectLifecycle = nil
                selectedSkill = nil
                refreshCollectionMountStatuses()
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func executeBatch(_ preview: ProjectBindingBatchPreview) {
        Task { @MainActor in
            if let failure = await prepareNativeHarnesses(preview.changeSet.configOperations) {
                store.errorMessage = failure
                return
            }
            runBatch(preview)
        }
    }

    private func runBatch(_ preview: ProjectBindingBatchPreview) {
        do {
            let result = try ProjectBindingService.executeBatchLifecycle(
                preview,
                modelContext: modelContext,
                skills: { store.skills },
                compatibility: try projectBindingCompatibility()
            )
            pendingProjectLifecycle = nil
            refreshProjectBindingOverview()
            defer { showNativeConfigOutcome(result.executionReport) }
            if result.finalization == .blocked {
                switch preview.executionProjection.operationSelection {
                case .reapplyOnly:
                    pendingProjectLifecycle = .reapply(
                        try ProjectBindingService.reapplyAllPreview(
                            modelContext: modelContext,
                            skills: store.skills,
                            compatibility: try projectBindingCompatibility()
                        )
                    )
                case .removalsOnly:
                    pendingProjectLifecycle = .cleanStale(
                        try ProjectBindingService.cleanStaleLinksPreview(
                            modelContext: modelContext,
                            skills: store.skills,
                            compatibility: try projectBindingCompatibility()
                        )
                    )
                case .all:
                    break
                }
                store.errorMessage = String(localized: "Some Project Binding changes could not be completed. The remaining items are still visible for retry.")
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func prepareBindingRemoval(_ binding: ProjectCollectionBindingRecord) {
        do {
            let preview = try ProjectBindingService.bindingRemovalPreview(
                bindingIDs: [binding.id],
                modelContext: modelContext,
                skills: store.skills,
                compatibility: try projectBindingCompatibility()
            )
            pendingProjectLifecycle = .removeBindings(
                title: bindingMenuLabel(binding),
                preview
            )
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func removeBindings(
        _ preview: ProjectBindingRemovalPreview,
        forceForget: Bool
    ) {
        do {
            let compatibility = try projectBindingCompatibility()
            let result = try ProjectBindingService.confirmBindingRemoval(
                preview,
                modelContext: modelContext,
                skills: { store.skills },
                compatibility: compatibility
            )
            defer { showNativeConfigOutcome(result.executionReport) }
            if result.finalization == .blocked && forceForget {
                let remaining = try ProjectBindingService.bindingRemovalPreview(
                    bindingIDs: preview.bindings.map(\.id),
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: compatibility
                )
                try ProjectBindingService.forceForgetBindings(
                    remaining,
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: compatibility
                )
            } else if result.finalization == .blocked {
                let fresh = try ProjectBindingService.bindingRemovalPreview(
                    bindingIDs: preview.bindings.map(\.id),
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: compatibility
                )
                let freshTitle = fresh.bindings.first.flatMap { snapshot in
                    projectBindingRecords.first { $0.id == snapshot.id }
                }.map(bindingMenuLabel) ?? "the selected Binding"
                pendingProjectLifecycle = .removeBindings(
                    title: freshTitle,
                    fresh
                )
                store.errorMessage = String(localized: "Project cleanup is incomplete. The Binding was kept so you can retry.")
                return
            }
            pendingProjectLifecycle = nil
            refreshProjectBindingOverview()
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func prepareUnresolvedDebt(retry: Bool) {
        do {
            let preview = try ProjectBindingService.unresolvedDebtPreview(
                ledgerIDs: unresolvedProjectLinks.map(\.id),
                modelContext: modelContext,
                skills: store.skills,
                compatibility: try projectBindingCompatibility()
            )
            pendingProjectLifecycle = retry ? .retryDebt(preview) : .dismissDebt(preview)
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func retryDebt(_ preview: ProjectBindingDebtPreview) {
        do {
            let result = try ProjectBindingService.retryUnresolvedDebt(
                preview,
                modelContext: modelContext,
                skills: { store.skills },
                compatibility: try projectBindingCompatibility()
            )
            pendingProjectLifecycle = nil
            if result.finalization == .blocked {
                let selectedIDs = Set(preview.ledgers.map(\.id))
                let remainingIDs = try modelContext.fetch(
                    FetchDescriptor<ManagedProjectLinkRecord>()
                ).filter {
                    selectedIDs.contains($0.id)
                        && $0.typedCleanupState == .unresolved
                }.map(\.id)
                if !remainingIDs.isEmpty {
                    pendingProjectLifecycle = .retryDebt(
                        try ProjectBindingService.unresolvedDebtPreview(
                            ledgerIDs: remainingIDs,
                            modelContext: modelContext,
                            skills: store.skills,
                            compatibility: try projectBindingCompatibility()
                        )
                    )
                }
                store.errorMessage = String(localized: "Some unresolved links still need attention. Their ledger records were kept for retry.")
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func dismissDebt(_ preview: ProjectBindingDebtPreview) {
        do {
            try ProjectBindingService.dismissUnresolvedDebt(
                preview,
                modelContext: modelContext
            )
            pendingProjectLifecycle = nil
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func prepareUnownedLinkRemoval(
        _ conflict: ProjectBindingConflict
    ) -> ProjectUnownedLinkRemovalPreview? {
        guard let projectID = conflict.projectID,
              let destinationID = conflict.destinationIDs.first,
              let linkPath = conflict.linkPath
        else {
            store.errorMessage = String(localized: "The unowned link preview is incomplete. Refresh Project Bindings and try again.")
            return nil
        }
        do {
            guard let preview = try ProjectBindingService.unownedLinkRemovalPreview(
                projectID: projectID,
                destinationID: destinationID,
                linkPath: linkPath,
                modelContext: modelContext,
                skills: store.skills,
                compatibility: try projectBindingCompatibility()
            ) else {
                store.errorMessage = String(localized: "The unowned link changed after preview. Refresh Project Bindings and try again.")
                return nil
            }
            return preview
        } catch {
            store.errorMessage = error.localizedDescription
            return nil
        }
    }

    private func removeUnownedLink(_ preview: ProjectUnownedLinkRemovalPreview) {
        do {
            let result = ProjectBindingService.removeSelectedUnownedLink(
                preview,
                modelContext: modelContext,
                skills: store.skills,
                compatibility: try projectBindingCompatibility()
            )
            switch result {
            case .removed:
                pendingProjectLifecycle = nil
            case let .skipped(reason):
                store.errorMessage = String(localized: "The unowned link was not removed: \(String(describing: reason)).")
            case let .failed(message):
                store.errorMessage = message
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func bindingMenuLabel(_ binding: ProjectCollectionBindingRecord) -> String {
        let project = boundProjectRecords.first { $0.id == binding.projectID }
            .map { URL(fileURLWithPath: $0.path).lastPathComponent }
            ?? String(localized: "Missing Project")
        let collection = collectionRecords.first { $0.id == binding.collectionID }?.name
            ?? String(localized: "Missing Collection")
        return "\(project) — \(collection)"
    }

    private func debtDismissalChangeSet(
        _ preview: ProjectBindingDebtPreview
    ) -> ProjectBindingChangeSet {
        ProjectBindingChangeSet(
            linksToCreate: [],
            linksToRemove: [],
            linksToRetarget: [],
            excludeEntriesToAdd: [],
            excludeEntriesToRemove: [],
            conflicts: [],
            unavailableProjects: [],
            unresolvedOwnedLinks: preview.ledgers.map {
                UnresolvedOwnedProjectLink(
                    ledgerID: $0.id,
                    projectID: $0.projectID,
                    linkPath: $0.linkPath,
                    reason: .cleanupDebt
                )
            },
            readerOutcomes: [],
            gitExcludeProbes: []
        )
    }

    private func removeSkillAfterLifecycleThrowing(
        _ skill: Skill,
        useTrash: Bool
    ) async throws {
        if useTrash {
            try await store.moveSkillToTrashThrowing(skill)
        } else {
            try await store.deleteSkillFromLibrary(skill)
        }
    }

    private func skillRemovalSourceStillExists(_ skill: Skill, useTrash: Bool) -> Bool {
        let target = useTrash
            ? skill.trashTargetURL
            : skill.canonicalPath ?? skill.trashTargetURL
        return FileManager.default.fileExists(atPath: target.path)
    }

    @discardableResult
    private func createCollection(name: String) -> CollectionRecord? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let id = UUID()
        let record = CollectionRecord(
            id: id,
            name: trimmed,
            sortOrder: collectionRecords.count,
            slug: CollectionSlug.unique(for: id, taken: Set(collectionRecords.map(\.slug)))
        )
        modelContext.insert(record)
        refreshCollectionMountStatuses()
        return record
    }

    private func requestSetMounted(
        collection: CollectionRecord,
        agentID: String,
        mount: Bool
    ) {
        guard !usesUIStateMatrixFixture else {
            _ = setMounted(collection: collection, agentID: agentID, mount: mount)
            return
        }
        if usesNativeRoute(collection: collection, agentID: agentID) {
            requestNativeChange(collection: collection, agentID: agentID, enable: mount)
            return
        }
        do {
            let preview = try ProjectBindingService.globalMountReaderImpactPreview(
                collectionID: collection.id,
                agentID: agentID,
                desiredMounted: mount,
                modelContext: modelContext,
                skills: store.skills,
                compatibility: try projectBindingCompatibility()
            )
            if preview.readerOutcomeChanges.isEmpty {
                _ = setMounted(
                    collection: collection,
                    agentID: agentID,
                    mount: mount,
                    expectedReaderImpact: preview
                )
            } else {
                pendingGlobalMountReaderImpact = preview
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func prepareLegacyMountMigration(_ phase: LegacyMountMigrationPhase) {
        do {
            let changeSet = try LegacyMountMigrationService.preview(
                phase: phase,
                modelContext: modelContext,
                skills: store.skills,
                compatibility: try projectBindingCompatibility()
            )
            pendingLegacyMountMigration = PendingLegacyMountMigration(changeSet: changeSet)
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func executeLegacyMountMigration(_ preview: LegacyMountMigrationChangeSet) {
        do {
            let compatibility = try projectBindingCompatibility()
            let report = LegacyMountMigrationService.execute(
                preview,
                modelContext: modelContext,
                skills: { store.skills },
                compatibility: compatibility
            )
            pendingLegacyMountMigration = nil
            refreshCollectionMountStatuses()
            if !report.skipped.isEmpty || !report.rollbackFailures.isEmpty {
                let skipped = report.skipped.prefix(3).map {
                    "\($0.linkPath): \(legacyMigrationSkipReasonText($0.reason))"
                }
                let rollbacks = report.rollbackFailures.prefix(3).map {
                    String(localized: "Rollback failed: \($0)")
                }
                store.errorMessage = ([
                    String(localized: "The Codex migration completed with items that need attention."),
                ] + skipped + rollbacks).joined(separator: "\n")
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func confirmGlobalMountReaderImpact(
        _ preview: GlobalMountReaderImpactPreview
    ) {
        do {
            let fresh = try ProjectBindingService.globalMountReaderImpactPreview(
                collectionID: preview.collectionID,
                agentID: preview.agentID,
                desiredMounted: preview.desiredMounted,
                modelContext: modelContext,
                skills: store.skills,
                compatibility: try projectBindingCompatibility()
            )
            guard fresh == preview,
                  let collection = collectionRecords.first(where: {
                      $0.id == preview.collectionID
                  }) else {
                store.errorMessage = String(localized: "The Agent Mount or Project Binding state changed. Review a fresh preview.")
                pendingGlobalMountReaderImpact = fresh
                return
            }
            pendingGlobalMountReaderImpact = nil
            _ = setMounted(
                collection: collection,
                agentID: preview.agentID,
                mount: preview.desiredMounted,
                expectedReaderImpact: preview
            )
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    /// 挂载/卸载 组→agent:先执行磁盘操作,再更新装载意图,最后刷新扫描与状态灯。
    @discardableResult
    private func setMounted(
        collection: CollectionRecord,
        agentID: String,
        mount: Bool,
        expectedReaderImpact: GlobalMountReaderImpactPreview? = nil
    ) -> Bool {
        #if DEBUG
        if usesUIStateMatrixFixture {
            setUIStateMatrixFixtureMounted(collection: collection, agentID: agentID, mount: mount)
            return true
        }
        #endif
        if let expectedReaderImpact {
            do {
                let fresh = try ProjectBindingService.globalMountReaderImpactPreview(
                    collectionID: collection.id,
                    agentID: agentID,
                    desiredMounted: mount,
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: try projectBindingCompatibility(),
                    previouslyRemovedAgentIDs: Set(
                        expectedReaderImpact.previouslyRemovedAgentIDs
                    )
                )
                guard fresh == expectedReaderImpact else {
                    store.errorMessage = String(localized: "The Agent Mount or Project Binding state changed. Review a fresh preview.")
                    return false
                }
            } catch {
                store.errorMessage = error.localizedDescription
                return false
            }
        }
        guard let definition = AgentRegistry.agent(id: agentID) else { return false }
        let resolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: store.skills)
        let dir = AgentRegistry.resolvedSkillsDir(for: definition)
        var operationSucceeded = true
        if mount {
            var report = MountReport(
                skipped: resolution.missingIDs.map {
                    .init(skillID: $0, reason: ActivationService.missingLibraryMemberReason)
                }
            )
            guard !resolution.members.isEmpty else {
                store.recordMountReport(report, collectionID: collection.id, agentID: agentID)
                refreshCollectionMountStatuses()
                return report.skipped.isEmpty
            }
            do {
                let mountReport = try ActivationService.mount(skills: resolution.members, agentSkillsDir: dir)
                report.changed.append(contentsOf: mountReport.changed)
                report.skipped.append(contentsOf: mountReport.skipped)
                if !collection.mountedAgentIDs.contains(agentID) {
                    collection.mountedAgentIDs.append(agentID)
                }
                store.recordMountReport(report, collectionID: collection.id, agentID: agentID)
            } catch {
                // 仅 agent skills 目录创建失败会抛出;逐技能错误已计入 report.skipped
                store.errorMessage = error.localizedDescription
                operationSucceeded = false
            }
        } else {
            let sharedIntentProtectedIDs = CollectionSupport.protectedMountedMemberIDs(
                excluding: collection,
                agentID: agentID,
                collections: collectionRecords,
                skills: store.skills,
                nativeEdges: NativeCollectionService.nativeEdges(modelContext: modelContext)
            )
            let projectProtectedIDs: Set<String>
            do {
                projectProtectedIDs = try ProjectBindingService.globalMountReaderImpactPreview(
                    collectionID: collection.id,
                    agentID: agentID,
                    desiredMounted: false,
                    modelContext: modelContext,
                    skills: store.skills,
                    compatibility: try projectBindingCompatibility()
                ).protectedProjectMemberSkillIDs
            } catch {
                store.errorMessage = error.localizedDescription
                return false
            }
            let allProtectedIDs = sharedIntentProtectedIDs.union(projectProtectedIDs)
            let sharedIntentProtected = resolution.members.filter {
                sharedIntentProtectedIDs.contains($0.persistenceID)
                    && !projectProtectedIDs.contains($0.persistenceID)
            }
            let projectProtected = resolution.members.filter {
                projectProtectedIDs.contains($0.persistenceID)
            }
            let unmountable = resolution.members.filter {
                !allProtectedIDs.contains($0.persistenceID)
            }
            let unmountReport = ActivationService.unmount(skills: unmountable, agentSkillsDir: dir)
            var report = unmountReport
            report.skipped.append(contentsOf: resolution.missingIDs.map {
                .init(skillID: $0, reason: ActivationService.missingLibraryMemberReason)
            })
            report.skipped.append(contentsOf: sharedIntentProtected.map {
                .init(skillID: $0.persistenceID, reason: ActivationService.sharedCollectionReferenceReason)
            })
            report.skipped.append(contentsOf: projectProtected.map {
                .init(skillID: $0.persistenceID, reason: ActivationService.projectBindingReferenceReason)
            })
            // 有残留(如实体目录不删除)时保留挂载意图:状态灯持续黄灯并可"重新应用",
            // 冲突不能伪装成卸载成功
            if unmountReport.skipped.isEmpty && resolution.missingIDs.isEmpty {
                collection.mountedAgentIDs.removeAll { $0 == agentID }
            }
            operationSucceeded = unmountReport.skipped.isEmpty
                && resolution.missingIDs.isEmpty
            store.recordMountReport(report, collectionID: collection.id, agentID: agentID)
        }
        refreshCollectionMountStatuses()
        Task {
            await store.reloadSkills()
            // 迁移会把 path-keyed id 变成 name-keyed id:重扫后按名重对成员 id
            reconcileCollectionMemberIDs()
            refreshCollectionMountStatuses()
        }
        return operationSucceeded
    }

    private func refreshCollectionMountStatuses() {
        #if DEBUG
        if usesUIStateMatrixFixture {
            applyUIStateMatrixFixtureStatuses(collections: collectionRecords)
            return
        }
        #endif
        let nativeEdges = NativeCollectionService.nativeEdges(modelContext: modelContext)
        let services = NativeCollectionService.supportedHarnessIDs
            .filter { harnessID in
                NativeHarnessSettingsRecord.mode(of: harnessID, in: nativeHarnessSettings) == .native
                    || nativeEdges.contains { $0.agentID == harnessID }
            }
            .compactMap { NativeCollectionService.live(harnessID: $0, modelContext: modelContext) }
        guard let first = services.first else {
            store.refreshMountStatuses(collections: collectionRecords)
            return
        }
        // One materialized tree serves every harness; sync it once.
        first.syncMaterialized(collections: collectionRecords, skills: store.skills)
        let ledger = (try? first.ledger()) ?? []
        let observations = Dictionary(uniqueKeysWithValues: services.map {
            ($0.adapter.harnessID, ($0, $0.adapter.observe(scope: .global, ledger: ledger)))
        })
        store.refreshMountStatuses(collections: collectionRecords) { collection, agentID in
            guard let (service, observation) = observations[agentID] else { return nil }
            let resolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: store.skills)
            // A Collection on the Mount route keeps Mount status, even on a native harness.
            guard NativeCollectionService.usesNativeRoute(
                collectionID: collection.id,
                harnessID: agentID,
                mode: NativeHarnessSettingsRecord.mode(of: agentID, in: nativeHarnessSettings),
                nativeEdges: nativeEdges,
                hasMountIntent: collection.mountedAgentIDs.contains(agentID),
                members: resolution.members,
                missingMemberIDs: resolution.missingIDs,
                materializer: service.materializer
            ) else { return nil }
            return service.status(
                collection: collection,
                members: resolution.members,
                missingMemberIDs: resolution.missingIDs,
                observation: observation,
                shadowing: NativeCollectionService.shadowing(
                    harnessID: agentID,
                    members: resolution.members,
                    folders: NativeCollectionService.nativeFolders(
                        harnessID: agentID, home: FileManager.default.homeDirectoryForCurrentUser)
                )
            )
        }
    }

    // MARK: - Native harness route

    /// Per Collection: see NativeCollectionService.usesNativeRoute. Default is Mount.
    private func usesNativeRoute(collection: CollectionRecord, agentID: String) -> Bool {
        guard NativeCollectionService.supportedHarnessIDs.contains(agentID) else { return false }
        let resolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: store.skills)
        return NativeCollectionService.usesNativeRoute(
            collectionID: collection.id,
            harnessID: agentID,
            mode: NativeHarnessSettingsRecord.mode(of: agentID, in: nativeHarnessSettings),
            nativeEdges: NativeCollectionService.nativeEdges(modelContext: modelContext),
            hasMountIntent: collection.mountedAgentIDs.contains(agentID),
            members: resolution.members,
            missingMemberIDs: resolution.missingIDs,
            materializer: CollectionMaterializer(root: AgentRegistry.skillsManagerHome())
        )
    }

    // MARK: - Agent switch

    private var ampToggleTitle: String {
        pendingAmpAgentsToggle == true
            ? String(localized: "Hide ~/.config/agents/skills in Amp?")
            : String(localized: "Show ~/.config/agents/skills in Amp again?")
    }

    private var ampToggleButton: String {
        pendingAmpAgentsToggle == true ? String(localized: "Hide") : String(localized: "Show")
    }

    private var ampToggleMessage: String {
        let key = AmpNativeAdapter.disableGlobalAgentsSkillsKey
        return pendingAmpAgentsToggle == true
            ? String(localized: "Sets \(key): true in ~/.config/amp/settings.json (backed up first). Amp stops loading every Skill in ~/.config/agents/skills, including Skills of other tools and Collections still on links.")
            : String(localized: "Removes \(key), which Skills Manager set, from ~/.config/amp/settings.json.")
    }

    private func prepareAgentSwitch(_ harnessID: String, _ direction: MountToNativeSwitch.Direction, keepLinks: Bool) {
        do {
            guard let switcher = MountToNativeSwitch.live(
                harnessID: harnessID, modelContext: modelContext, skills: store.skills,
                compatibility: try projectBindingCompatibility())
            else { return }
            pendingAgentSwitch = try switcher.plan(direction, keepLinks: keepLinks, skills: store.skills)
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func executeAgentSwitch(_ plan: MountToNativeSwitch.Plan) {
        isSwitchingAgent = true
        Task { @MainActor in
            defer { isSwitchingAgent = false }
            do {
                guard let switcher = MountToNativeSwitch.live(
                    harnessID: plan.harnessID, modelContext: modelContext, skills: store.skills,
                    compatibility: try projectBindingCompatibility())
                else { return }
                let result = try await switcher.execute(plan, skills: store.skills)
                let lines = result.failed.map(\.1) + result.warnings
                    + (result.keptLinks.isEmpty ? [] : [String(localized: "Links kept: \(result.keptLinks.joined(separator: ", "))")])
                if !lines.isEmpty { store.errorMessage = lines.joined(separator: "\n") }
            } catch {
                store.errorMessage = error.localizedDescription
            }
            refreshCollectionMountStatuses()
            await store.reloadSkills()
            refreshCollectionMountStatuses()
        }
    }

    /// Amp's `disableGlobalAgentsSkills`, offered only once Amp is native: it hides canonical,
    /// which is Amp's Mount folder (spec §4.4). The record marks that Skills Manager set it.
    private func setAmpAgentsToggle(_ enabled: Bool) {
        guard NativeHarnessSettingsRecord.mode(of: AmpNativeAdapter.harnessID, in: nativeHarnessSettings) == .native,
              let amp = NativeCollectionService.liveAdapter(harnessID: AmpNativeAdapter.harnessID) as? AmpNativeAdapter
        else { return }
        let record = nativeHarnessSettings.first { $0.harnessID == AmpNativeAdapter.harnessID }
        switch amp.planToggle(key: AmpNativeAdapter.disableGlobalAgentsSkillsKey, enabled: enabled,
                              setByApp: record?.disableGlobalAgentsSkills == true) {
        case .unchanged:
            record?.disableGlobalAgentsSkills = enabled ? record?.disableGlobalAgentsSkills : nil
        case let .edit(edit):
            do {
                _ = try ConfigFileWriter(backupRoot: amp.backupRoot).write(edit.newText, replacing: edit.snapshot)
                record?.disableGlobalAgentsSkills = enabled ? true : nil
            } catch {
                store.errorMessage = error.localizedDescription
            }
        case let .refused(refusal):
            store.errorMessage = ProjectNativeConfigPlanner.describe(refusal)
        }
        try? modelContext.save()
    }

    private func requestNativeChange(collection: CollectionRecord, agentID: String, enable: Bool) {
        let resolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: store.skills)
        guard let service = NativeCollectionService.live(harnessID: agentID, modelContext: modelContext) else { return }
        do {
            pendingNativeChange = try service.preview(
                enable ? .enable : .disable,
                collection: collection,
                members: resolution.members,
                missingMemberIDs: resolution.missingIDs,
                allCollections: collectionRecords
            )
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func applyNativeChange(_ preview: NativeCollectionService.Preview) {
        guard let collection = collectionRecords.first(where: { $0.id == preview.collectionID }) else { return }
        let members = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: store.skills).members
        guard let service = NativeCollectionService.live(harnessID: preview.harnessID, modelContext: modelContext) else { return }
        Task { @MainActor in
            do {
                let result = try await service.apply(preview, collection: collection, members: members)
                if !result.warnings.isEmpty {
                    store.errorMessage = result.warnings.joined(separator: "\n")
                }
                // Links kept by the switch (or left by a failed check) would keep loading the
                // bare names. Off means off: remove the ones Mount owns and nothing else needs.
                if preview.action == .disable, !collection.mountedAgentIDs.contains(preview.harnessID) {
                    _ = setMounted(collection: collection, agentID: preview.harnessID, mount: false)
                }
            } catch {
                store.errorMessage = error.localizedDescription
            }
            refreshCollectionMountStatuses()
        }
    }

    private func reconcileCollectionMemberIDs() {
        guard pendingProjectLifecycle == nil else { return }
        // This only rewrites legacy IDs that resolve to the same physical Skill.
        // Never let identity reconciliation invalidate an open filesystem preview.
        for collection in collectionRecords {
            let reconciled = CollectionSupport.reconcileMemberIDs(collection.memberSkillIDs, skills: store.skills)
            if collection.memberSkillIDs != reconciled {
                collection.memberSkillIDs = reconciled
            }
        }
        // Project link rows on a pre-3.0 shared GitHub ID: the link's name says which Skill.
        let rows = (try? modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>())) ?? []
        for row in rows {
            if let skillID = CollectionSupport.reconciledLinkSkillID(row.skillID, linkPath: row.linkPath, skills: store.skills),
               skillID != row.skillID {
                row.skillID = skillID
            }
        }
    }

    private func refreshSkillsCommand() {
        #if DEBUG
        if usesUIStateMatrixFixture {
            seedUIStateMatrixFixture()
            return
        }
        #endif
        Task { await store.reloadSkills() }
    }

    /// What mount and binding state depends on. A star or a translated description changes
    /// `store.skills` but none of this, so it no longer re-runs those refreshes.
    private var skillPlacementSignature: [String] {
        store.skills.map { skill in
            [skill.id, skill.persistenceID, skill.directoryPath.path, skill.canonicalPath?.path ?? "",
             skill.installState.rawValue, skill.compatibleAgents.joined(separator: ",")]
                .joined(separator: "|")
        }
    }

    /// Toggles a skill's star in both SwiftData and the state file shared with the TUI.
    private func toggleStar(for skill: Skill) {
        let newValue = !skill.isStarred
        let record = SkillRecord.recordForStarWrite(for: skill, in: modelContext)
        record.isStarred = newValue
        guard !usesUIStateMatrixFixture else {
            if let index = store.skills.firstIndex(where: { $0.id == skill.id }) {
                store.skills[index].isStarred = newValue
            }
            return
        }
        store.setSkillStarred(skill, isStarred: newValue)
    }

    #if DEBUG
    private static let uiStateMatrixAgentIDs = ["claude-code", "codex", "cursor"]

    private static var uiStateMatrixAgents: [AgentDefinition] {
        uiStateMatrixAgentIDs.compactMap { AgentRegistry.agent(id: $0) }
    }

    private func seedUIStateMatrixFixture() {
        let arguments = ProcessInfo.processInfo.arguments
        let skills = arguments.contains("--ui-state-matrix-empty") ? [] : Skill.mockSkills
        store.skills = skills
        store.conflicts = []
        store.discoverableSkills = []
        store.discoverSearchResults = []
        store.discoverableSkillDetails = [:]
        store.discoverableSkillTotal = 0

        guard !skills.isEmpty else {
            selectedFilter = .controlCenter
            applyUIStateMatrixFixtureStatuses(collections: [])
            return
        }

        let collections: [CollectionRecord]
        if collectionRecords.isEmpty {
            let ids = skills.map(\.persistenceID)
            collections = [
                CollectionRecord(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000201")!,
                    name: String(localized: "2.0 RC: Mounted"),
                    sortOrder: 0,
                    memberSkillIDs: Array(ids.prefix(2)),
                    mountedAgentIDs: ["claude-code"]
                ),
                CollectionRecord(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000202")!,
                    name: String(localized: "2.0 RC: Partially Missing"),
                    sortOrder: 1,
                    memberSkillIDs: [ids[2], "legacy:missing-skill"],
                    mountedAgentIDs: ["codex"]
                ),
                CollectionRecord(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000203")!,
                    name: String(localized: "2.0 RC: Empty Collection"),
                    sortOrder: 2,
                    memberSkillIDs: [],
                    mountedAgentIDs: ["cursor"]
                ),
                CollectionRecord(
                    id: UUID(uuidString: "00000000-0000-0000-0000-000000000204")!,
                    name: String(localized: "2.0 RC: Shared Mount"),
                    sortOrder: 3,
                    memberSkillIDs: [ids[0]],
                    mountedAgentIDs: ["claude-code"]
                ),
            ]
            for collection in collections {
                modelContext.insert(collection)
            }
            do {
                try modelContext.save()
            } catch {
                store.errorMessage = "UI state matrix fixture failed: \(error.localizedDescription)"
            }
        } else {
            collections = collectionRecords
        }

        if arguments.contains("--ui-state-matrix-project-bindings") {
            seedProjectBindingUIFixture(
                collections: collections,
                accessDenied: arguments.contains(
                    "--ui-state-matrix-project-bindings-access-denied"
                )
            )
        }
        if arguments.contains("--ui-state-matrix-project-bindings-project") {
            selectedFilter = .project
            store.currentProjectURL = URL(fileURLWithPath: "/Users/example/ExampleProject")
            store.projectSkills = Array(skills.prefix(2))
        } else {
            selectedFilter = .controlCenter
        }
        applyUIStateMatrixFixtureStatuses(collections: collections)
        if arguments.contains("--ui-state-matrix-project-lifecycle") {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                pendingProjectLifecycle = .reapply(Self.projectLifecycleUIFixture())
            }
        }
        if arguments.contains("--ui-state-matrix-project-binding-preview"),
           let collection = collections.last {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                pendingProjectBindingSetup = Self.projectBindingConfirmationUIFixture(
                    collection: collection
                )
            }
        }
        if arguments.contains("--ui-state-matrix-project-binding-access-recovery"),
           let collection = collections.first {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                pendingProjectBindingAccessRecovery = PendingProjectBindingAccessRecovery(
                    collectionID: collection.id,
                    projectURL: URL(fileURLWithPath: "/Users/example/Documents/PrivateProject")
                )
            }
        }
        if arguments.contains("--ui-state-matrix-update-drift") {
            store.pendingUpdateOverwrite = skills[0]
        }
    }

    private func applyUIStateMatrixFixtureStatuses(collections: [CollectionRecord]) {
        var statuses: [String: MountStatus] = [:]
        var reports: [String: MountReport] = [:]
        for collection in collections {
            let resolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: store.skills)
            for agentID in collection.mountedAgentIDs {
                let key = "\(collection.id.uuidString):\(agentID)"
                statuses[key] = ActivationService.status(
                    intentMounted: true,
                    linkedCount: resolution.members.count,
                    memberCount: collection.memberSkillIDs.count
                )
                var report = MountReport(changed: resolution.members.map(\.persistenceID))
                report.skipped = resolution.missingIDs.map {
                    .init(skillID: $0, reason: ActivationService.missingLibraryMemberReason)
                }
                if !report.skipped.isEmpty {
                    reports[key] = report
                }
            }
        }
        store.mountStatuses = statuses
        store.mountReports = reports
    }

    private func seedProjectBindingUIFixture(
        collections: [CollectionRecord],
        accessDenied: Bool
    ) {
        guard let collection = collections.first else { return }
        let firstProjectID = UUID(uuidString: "00000000-0000-0000-0000-000000000311")!
        let secondProjectID = UUID(uuidString: "00000000-0000-0000-0000-000000000312")!
        let firstBindingID = UUID(uuidString: "00000000-0000-0000-0000-000000000321")!
        let secondBindingID = UUID(uuidString: "00000000-0000-0000-0000-000000000322")!
        if boundProjectRecords.isEmpty {
            modelContext.insert(BoundProjectRecord(
                id: firstProjectID,
                path: "/Users/example/ExampleProject",
                volumeIdentifier: "fixture-volume",
                fileResourceIdentifier: "fixture-project-one",
                manageGitExclude: true
            ))
            modelContext.insert(BoundProjectRecord(
                id: secondProjectID,
                path: "/Volumes/Team/Long Project Name",
                volumeIdentifier: "fixture-volume",
                fileResourceIdentifier: "fixture-project-two"
            ))
            modelContext.insert(ProjectCollectionBindingRecord(
                id: firstBindingID,
                projectID: firstProjectID,
                collectionID: collection.id,
                destinationIDs: ["agents-project-skills"]
            ))
            modelContext.insert(ProjectCollectionBindingRecord(
                id: secondBindingID,
                projectID: secondProjectID,
                collectionID: collection.id,
                destinationIDs: ["agents-project-skills"]
            ))
            try? modelContext.save()
        }

        let firstKey = ExpectedProjectLinkKey(
            projectID: firstProjectID,
            physicalDestinationPath: "/Users/example/ExampleProject/.agents/skills",
            linkName: "review"
        )
        let secondKey = ExpectedProjectLinkKey(
            projectID: secondProjectID,
            physicalDestinationPath: "/Volumes/Team/Long Project Name/.agents/skills",
            linkName: "review"
        )
        let unavailable: [ProjectBindingUnavailableProject] = accessDenied ? [
            ProjectBindingUnavailableProject(
                projectID: secondProjectID,
                bindingIDs: [secondBindingID],
                reason: .validationFailed(.accessDenied)
            ),
        ] : []
        let conflicts: [ProjectBindingConflict] = accessDenied ? [] : [
            ProjectBindingConflict(
                projectID: secondProjectID,
                bindingIDs: [secondBindingID],
                destinationIDs: ["agents-project-skills"],
                skillIDs: ["local:review"],
                linkPath: secondKey.physicalDestinationPath + "/review",
                kind: .realObject
            ),
        ]
        projectBindingChangeSet = ProjectBindingChangeSet(
            linksToCreate: [],
            linksToRemove: [],
            linksToRetarget: [],
            excludeEntriesToAdd: [],
            excludeEntriesToRemove: [],
            conflicts: conflicts,
            unavailableProjects: unavailable,
            unresolvedOwnedLinks: [],
            readerOutcomes: [
                ProjectBindingReaderOutcome(
                    key: firstKey,
                    bindingIDs: [firstBindingID],
                    destinationID: "agents-project-skills",
                    surfaceID: "codex-cli",
                    diagnostics: [ReaderDiagnostic(
                        readerID: "codex",
                        surfaceID: "codex-cli",
                        kind: .codexCoexistingDuplicate(scope: .user),
                        severity: .compatibilityNote,
                        relatedPath: URL(fileURLWithPath: "/Users/example/.agents/skills/review")
                    )]
                ),
                ProjectBindingReaderOutcome(
                    key: secondKey,
                    bindingIDs: [secondBindingID],
                    destinationID: "agents-project-skills",
                    surfaceID: "codex-cli",
                    diagnostics: [ReaderDiagnostic(
                        readerID: "codex",
                        surfaceID: "codex-cli",
                        kind: .environmentNotFullyVerifiable(
                            scopeID: "codex-system",
                            reason: "Bundled scope is not inspectable."
                        ),
                        severity: .compatibilityNote,
                        relatedPath: nil
                    )]
                ),
            ],
            gitExcludeProbes: []
        )
        if let version = SemanticReaderVersion.parse(from: "0.148.0") {
            readerVersionAssessments["codex-cli"] = .allowedNotRevalidated(version)
        }
    }

    private func setUIStateMatrixFixtureMounted(collection: CollectionRecord, agentID: String, mount: Bool) {
        if mount {
            if !collection.mountedAgentIDs.contains(agentID) {
                collection.mountedAgentIDs.append(agentID)
            }
        } else {
            collection.mountedAgentIDs.removeAll { $0 == agentID }
        }
        applyUIStateMatrixFixtureStatuses(collections: collectionRecords)
    }

    private static func projectLifecycleUIFixture() -> ProjectBindingBatchPreview {
        let projectID = UUID(uuidString: "00000000-0000-0000-0000-000000000301")!
        let key = ExpectedProjectLinkKey(
            projectID: projectID,
            physicalDestinationPath: "/Users/example/Project/.agents/skills",
            linkName: "review"
        )
        let changeSet = ProjectBindingChangeSet(
            linksToCreate: [ProjectLinkCreate(
                key: key,
                linkPath: "/Users/example/Project/.agents/skills/review",
                targetPath: "/Users/example/.agents/skills/review",
                bindingIDs: [UUID(uuidString: "00000000-0000-0000-0000-000000000302")!],
                destinationIDs: ["agents-project-skills"],
                skillIDs: ["local:review"],
                existingLedgerID: nil
            )],
            linksToRemove: [],
            linksToRetarget: [],
            excludeEntriesToAdd: ["/.agents/skills/review"],
            excludeEntriesToRemove: [],
            conflicts: [],
            unavailableProjects: [],
            unresolvedOwnedLinks: [],
            readerOutcomes: [],
            gitExcludeProbes: []
        )
        return ProjectBindingBatchPreview(
            executionProjection: ProjectBindingIntentProjection(
                operationSelection: .reapplyOnly
            ),
            changeSet: changeSet
        )
    }

    private static func projectBindingConfirmationUIFixture(
        collection: CollectionRecord
    ) -> PendingProjectBindingSetup {
        let projectID = UUID(uuidString: "00000000-0000-0000-0000-000000000311")!
        let bindingID = UUID(uuidString: "00000000-0000-0000-0000-000000000329")!
        let key = ExpectedProjectLinkKey(
            projectID: projectID,
            physicalDestinationPath: "/Users/example/ExampleProject/.agents/skills",
            linkName: "release-notes"
        )
        let intent = ProjectBindingIntentSnapshot(
            id: bindingID,
            projectID: projectID,
            collectionID: collection.id,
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
                        relatedPath: URL(
                            fileURLWithPath: "/Users/example/.agents/skills/release-notes"
                        )
                    )]
                )],
                gitExcludeProbes: []
            )
        )
        return PendingProjectBindingSetup(
            id: bindingID,
            collectionID: collection.id,
            projectID: projectID,
            proposedProject: nil,
            draft: ProjectBindingDraft(
                id: bindingID,
                collectionName: collection.name,
                projectName: "ExampleProject",
                projectPath: "/Users/example/ExampleProject",
                destinations: [ProjectBindingDestinationOption(
                    id: "agents-project-skills",
                    path: ".agents/skills",
                    readerSummary: "codex-cli · 0.148.0, not revalidated"
                )],
                allowsGitExcludeChoice: false,
                initialGitExcludeEnabled: true
            ),
            initialPreview: preview
        )
    }
    #endif
}

private struct ProjectBindingLifecyclePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pendingUnownedRemoval: ProjectUnownedLinkRemovalPreview?

    let title: String
    let message: String
    let changeSet: ProjectBindingChangeSet
    let projectNames: [UUID: String]
    var readerOutcomeChanges: [ProjectBindingReaderOutcomeChange] = []
    let primaryTitle: String
    var secondaryTitle: String? = nil
    var primaryIsDestructive = false
    var secondaryIsDestructive = false
    let onPrimary: () -> Void
    var onSecondary: (() -> Void)? = nil
    var unownedLinkPreview: ((ProjectBindingConflict) -> ProjectUnownedLinkRemovalPreview?)? = nil
    var onRemoveUnownedLink: ((ProjectUnownedLinkRemovalPreview) -> Void)? = nil
    /// A choice that changes this preview, shown under the message.
    var option: (title: String, isOn: Binding<Bool>)? = nil

    private var projectIDs: [UUID] {
        let values = changeSet.linksToCreate.map(\.key.projectID)
            + changeSet.linksToRemove.map(\.projectID)
            + changeSet.linksToRetarget.map(\.key.projectID)
            + changeSet.unavailableProjects.map(\.projectID)
            + changeSet.unresolvedOwnedLinks.map(\.projectID)
            + changeSet.conflicts.compactMap(\.projectID)
            + changeSet.gitExcludeProbes.map(\.projectID)
            + changeSet.readerOutcomes.map(\.key.projectID)
            + readerOutcomeChanges.map(\.key.projectID)
        return Array(Set(values)).sorted { lhs, rhs in
            projectLabel(lhs) < projectLabel(rhs)
        }
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) { dismiss() }
    }

    @ViewBuilder
    private var secondaryButton: some View {
        if let secondaryTitle, let onSecondary {
            Button(secondaryTitle, role: secondaryIsDestructive ? .destructive : nil, action: onSecondary)
        }
    }

    private var primaryButton: some View {
        Button(primaryTitle, role: primaryIsDestructive ? .destructive : nil, action: onPrimary)
            .keyboardShortcut(.defaultAction)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let option {
                    Toggle(option.title, isOn: option.isOn)
                }

                if projectIDs.isEmpty {
                    ContentUnavailableView(
                        "No Project Filesystem Changes",
                        systemImage: "checkmark.circle",
                        description: Text("The model change does not need to create, retarget, or remove a Project link.")
                    )
                } else {
                    List(projectIDs, id: \.self) { projectID in
                        DisclosureGroup {
                            ForEach(details(for: projectID), id: \.self) { detail in
                                Text(detail)
                                    .textSelection(.enabled)
                            }
                            if let unownedLinkPreview {
                                ForEach(
                                    Array(unownedConflicts(for: projectID).enumerated()),
                                    id: \.offset
                                ) { _, conflict in
                                    Button("Review Unowned Link Removal…") {
                                        pendingUnownedRemoval = unownedLinkPreview(conflict)
                                    }
                                    .accessibilityHint(conflict.linkPath ?? "")
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(projectLabel(projectID))
                                Text(summary(for: projectID))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityLabel("\(projectLabel(projectID)), \(summary(for: projectID))")
                    }
                    .listStyle(.inset)
                }

                Divider()
                // Long translations (German, Spanish, Korean…) don't fit in one row:
                // stack the buttons instead of truncating their titles.
                ViewThatFits(in: .horizontal) {
                    HStack {
                        cancelButton
                        Spacer()
                        secondaryButton
                        primaryButton
                    }
                    VStack(alignment: .trailing, spacing: 8) {
                        primaryButton
                        secondaryButton
                        cancelButton
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(20)
            .navigationTitle(title)
        }
        .frame(minWidth: 620, minHeight: 430)
        .alert(
            "Remove Unowned Link?",
            isPresented: Binding(
                get: { pendingUnownedRemoval != nil },
                set: { if !$0 { pendingUnownedRemoval = nil } }
            ),
            presenting: pendingUnownedRemoval
        ) { preview in
            Button("Remove Unowned Link", role: .destructive) {
                pendingUnownedRemoval = nil
                onRemoveUnownedLink?(preview)
            }
            Button("Cancel", role: .cancel) {
                pendingUnownedRemoval = nil
            }
        } message: { preview in
            Text("This exact symlink is not in the Skills Manager ledger. Its path and raw target will be checked again before removal.\n\nPath: \(preview.linkPath)\nTarget: \(preview.rawTargetPath)")
        }
    }

    private func projectLabel(_ id: UUID) -> String {
        projectNames[id] ?? String(localized: "Project \(id.uuidString.prefix(8))")
    }

    private func summary(for projectID: UUID) -> String {
        let createCount = changeSet.linksToCreate.filter { $0.key.projectID == projectID }.count
        let retargetCount = changeSet.linksToRetarget.filter { $0.key.projectID == projectID }.count
        let removeCount = changeSet.linksToRemove.filter { $0.projectID == projectID }.count
        let attentionCount = changeSet.unavailableProjects.filter { $0.projectID == projectID }.count
            + changeSet.unresolvedOwnedLinks.filter { $0.projectID == projectID }.count
            + changeSet.conflicts.filter { $0.projectID == projectID }.count
            + changeSet.gitExcludeProbes.filter {
                $0.projectID == projectID
                    && ProjectBindingService.gitExcludeNeedsAttention($0.state)
            }.count
            + changeSet.readerOutcomes.filter {
                $0.key.projectID == projectID
                    && $0.diagnostics.contains { $0.severity == .actionRequired }
            }.count
            + changeSet.configOperations.filter { $0.projectID == projectID && $0.isBlocked }.count
            + readerOutcomeChanges.filter {
                $0.key.projectID == projectID
                    && ($0.before + $0.after).contains { $0.severity == .actionRequired }
            }.count
        let readerCount = changeSet.readerOutcomes.filter {
            $0.key.projectID == projectID
        }.count + readerOutcomeChanges.filter {
            $0.key.projectID == projectID
        }.count
        let configCount = changeSet.configOperations.filter { $0.projectID == projectID }.count
        return String(localized: "Create \(createCount) · Retarget \(retargetCount) · Remove \(removeCount) · Config \(configCount) · Reader \(readerCount) · Attention \(attentionCount)")
    }

    private func details(for projectID: UUID) -> [String] {
        var details = changeSet.linksToCreate.filter {
            $0.key.projectID == projectID
        }.map { String(localized: "Create \($0.linkPath)") }
        details += changeSet.linksToRetarget.filter {
            $0.key.projectID == projectID
        }.map { String(localized: "Retarget \($0.linkPath)") }
        details += changeSet.linksToRemove.filter {
            $0.projectID == projectID
        }.map { String(localized: "Remove owned link \($0.linkPath)") }
        details += changeSet.configOperations.filter { $0.projectID == projectID }.flatMap { operation in
            [operation.action == .enable
                ? String(localized: "Enable \(operation.collectionName) in \(operation.harnessID) project config")
                : String(localized: "Remove \(operation.collectionName) from \(operation.harnessID) project config")]
                + projectNativeConfigDetails(operation)
        }
        details += changeSet.unavailableProjects.filter {
            $0.projectID == projectID
        }.map {
            switch $0.reason {
            case .missingRecord:
                return String(localized: "The Project record is missing.")
            case let .validationFailed(issue):
                return projectBindingIssueText(issue)
            }
        }
        details += changeSet.unresolvedOwnedLinks.filter {
            $0.projectID == projectID
        }.map { String(localized: "Unresolved owned link: \($0.linkPath)") }
        details += changeSet.conflicts.filter {
            $0.projectID == projectID
        }.map { conflict in
            let reason = projectBindingConflictText(conflict.kind)
            guard let path = conflict.linkPath else { return reason }
            return reason + "\n" + String.localizedStringWithFormat(
                String(localized: "Path: %@"), path
            )
        }
        let gitProbes = changeSet.gitExcludeProbes.filter {
            $0.projectID == projectID
        }
        details += gitProbes.flatMap { probe in
            let diff = gitExcludeEntryDiff(probe)
            return diff.added.map {
                String.localizedStringWithFormat(
                    String(localized: "Add local Git exclusion: %@"), $0
                )
            } + diff.removed.map {
                String.localizedStringWithFormat(
                    String(localized: "Remove local Git exclusion: %@"), $0
                )
            }
        }
        details += gitProbes.filter {
            $0.projectID == projectID
                && ProjectBindingService.gitExcludeNeedsAttention($0.state)
        }.map { gitExcludeStateText($0.state) }
        details += changeSet.readerOutcomes.filter {
            $0.key.projectID == projectID
        }.flatMap { outcome in
            outcome.diagnostics.map {
                String(localized: "Reader \(outcome.surfaceID): \(localizedReaderDiagnosticText($0))")
            }
        }
        details += readerOutcomeChanges.filter {
            $0.key.projectID == projectID
        }.map { change in
            let before = change.before.map(localizedReaderDiagnosticText).joined(separator: "; ")
            let after = change.after.map(localizedReaderDiagnosticText).joined(separator: "; ")
            return String(localized: "Reader \(change.surfaceID): \(before) → \(after)")
        }
        return details.isEmpty ? [String(localized: "No filesystem operation is required.")] : details
    }

    private func unownedConflicts(for projectID: UUID) -> [ProjectBindingConflict] {
        changeSet.conflicts.filter {
            $0.projectID == projectID && $0.kind == .unownedCanonicalLink
        }
    }
}

private struct GlobalMountReaderImpactSheet: View {
    @Environment(\.dismiss) private var dismiss

    let preview: GlobalMountReaderImpactPreview
    let projectNames: [UUID: String]
    let onConfirm: () -> Void

    private var projectIDs: [UUID] {
        Array(Set(preview.readerOutcomeChanges.map(\.key.projectID))).sorted {
            projectLabel($0) < projectLabel($1)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(preview.desiredMounted
                    ? String(localized: "This Agent Mount changes how the listed Reader surfaces may discover same-name Project Skills. It does not modify Project links.")
                    : String(localized: "This Agent Unmount changes how the listed Reader surfaces may discover same-name Project Skills. Project links remain in place."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                List(projectIDs, id: \.self) { projectID in
                    DisclosureGroup {
                        ForEach(
                            Array(changes(for: projectID).enumerated()),
                            id: \.offset
                        ) { _, change in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(change.surfaceID) · \(change.key.linkName)")
                                    .font(.headline)
                                Text("Before: \(change.before.map(localizedReaderDiagnosticText).joined(separator: "; "))")
                                Text("After: \(change.after.map(localizedReaderDiagnosticText).joined(separator: "; "))")
                            }
                            .textSelection(.enabled)
                            .padding(.vertical, 4)
                        }
                    } label: {
                        Text(projectLabel(projectID))
                    }
                }
                .listStyle(.inset)

                Divider()
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }
                    Spacer()
                    Button(preview.desiredMounted ? String(localized: "Continue Mount") : String(localized: "Continue Unmount")) {
                        onConfirm()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .navigationTitle("Review Reader Impact")
        }
        .frame(minWidth: 620, minHeight: 430)
    }

    private func projectLabel(_ id: UUID) -> String {
        projectNames[id] ?? String(localized: "Project \(id.uuidString.prefix(8))")
    }

    private func changes(for projectID: UUID) -> [ProjectBindingReaderOutcomeChange] {
        preview.readerOutcomeChanges.filter { $0.key.projectID == projectID }
    }
}

private struct LegacyMountMigrationPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss

    let changeSet: LegacyMountMigrationChangeSet
    let onConfirm: () -> Void

    private var operationCount: Int {
        switch changeSet.phase {
        case .createOfficialLinks: changeSet.linksToCreate.count
        case .cleanupLegacyLinks: changeSet.legacyLinksToRemove.count
        }
    }

    private var title: String {
        switch changeSet.phase {
        case .createOfficialLinks: String(localized: "Create Official Codex Links")
        case .cleanupLegacyLinks: String(localized: "Clean Up Legacy Codex Links")
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                if !changeSet.releaseGateSatisfied {
                    Label(
                        "Migration is blocked until both Stable Reader Canaries pass. Existing ~/.codex/skills links will remain unchanged.",
                        systemImage: "lock.trianglebadge.exclamationmark"
                    )
                    .foregroundStyle(.orange)
                } else {
                    Text(changeSet.phase == .createOfficialLinks
                        ? String(localized: "Official links are created in ~/.agents/skills first. No legacy link is removed by this operation.")
                        : String(localized: "Only exact 2.0-managed legacy symlinks with a verified official replacement are removed. Reader impact is rechecked before every removal."))
                        .foregroundStyle(.secondary)
                }

                List {
                    migrationImpactSection(
                        String(localized: "Will become discoverable by"),
                        entries: changeSet.readerImpact.willBecomeDiscoverableBy
                    )
                    migrationImpactSection(
                        String(localized: "May stop being discoverable by"),
                        entries: changeSet.readerImpact.mayStopBeingDiscoverableBy
                    )
                    migrationImpactSection(
                        String(localized: "May create duplicate discovery in"),
                        entries: changeSet.readerImpact.mayCreateDuplicateDiscoveryIn
                    )
                    migrationImpactSection(
                        String(localized: "Reader impact unknown"),
                        entries: changeSet.readerImpact.unknown
                    )

                    Section("Filesystem ChangeSet") {
                        ForEach(changeSet.linksToCreate, id: \.officialLinkPath) {
                            Text("Create \($0.officialLinkPath) → \($0.canonicalTargetPath)")
                                .textSelection(.enabled)
                        }
                        ForEach(changeSet.legacyLinksToRemove, id: \.legacyLinkPath) {
                            Text("Remove exact legacy link \($0.legacyLinkPath)")
                                .textSelection(.enabled)
                        }
                        ForEach(changeSet.alreadySatisfied, id: \.linkName) {
                            Text("Already satisfied: \($0.officialLinkPath)")
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        ForEach(Array(changeSet.conflicts.enumerated()), id: \.offset) { _, item in
                            Text("Conflict: \(item.linkPath ?? item.skillIDs.joined(separator: ", ")) — \(String(describing: item.reason))")
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                        }
                        ForEach(changeSet.preservedLegacyLinks, id: \.linkPath) { item in
                            Text("Preserve \(item.linkPath) — \(String(describing: item.reason))")
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        if operationCount == 0,
                           changeSet.conflicts.isEmpty,
                           changeSet.preservedLegacyLinks.isEmpty {
                            Text("No migration filesystem change is required.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .listStyle(.inset)

                Divider()
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }
                    Spacer()
                    if changeSet.phase == .cleanupLegacyLinks {
                        Button("Remove Exact Legacy Links", role: .destructive) {
                            onConfirm()
                        }
                        .disabled(operationCount == 0 || !changeSet.readerImpact.cleanupAuthorized)
                        .keyboardShortcut(.defaultAction)
                    } else {
                        Button("Create Official Links") { onConfirm() }
                            .disabled(operationCount == 0 || !changeSet.releaseGateSatisfied)
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(20)
            .navigationTitle(title)
        }
        .frame(minWidth: 700, minHeight: 520)
    }

    @ViewBuilder
    private func migrationImpactSection(
        _ title: String,
        entries: [LegacyReaderImpactEntry]
    ) -> some View {
        if !entries.isEmpty {
            Section(title) {
                ForEach(entries, id: \.reader.id) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.reader.displayName)
                        Text("\(entry.affectedLinkNames.count) link(s) · \(entry.evidenceSummary)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private func legacyMigrationSkipReasonText(
    _ reason: LegacyMountMigrationSkipReason
) -> String {
    switch reason {
    case .stalePreview:
        String(localized: "State changed after preview")
    case .conflict:
        String(localized: "Filesystem conflict")
    case .readerImpactUnknown:
        String(localized: "Reader impact is not fully established")
    case .postconditionFailed:
        String(localized: "Postcondition failed")
    case let .revalidationFailed(message):
        String(localized: "Could not revalidate: \(message)")
    case let .executionFailed(message):
        String(localized: "Filesystem operation failed: \(message)")
    }
}

#Preview {
    ContentView()
        .modelContainer(
            for: [
                SkillRecord.self,
                CollectionRecord.self,
                BoundProjectRecord.self,
                ProjectCollectionBindingRecord.self,
                ManagedProjectLinkRecord.self,
            ],
            inMemory: true
        )
        .frame(width: 1100, height: 700)
}

/// Opens the Import panel, optionally with Skills already selected.
struct ImportRequest: Identifiable {
    let id = UUID()
    let preselected: Set<String>
}

/// Skills waiting for the Collection picker: one from a row, several from a selection.
struct CollectionAddRequest: Identifiable {
    let id = UUID()
    let skills: [Skill]
}
