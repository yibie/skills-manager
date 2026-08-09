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
        "The Skill source operation failed: \(operationError.localizedDescription) "
            + "Restoring Collection membership also failed: "
            + compensationError.localizedDescription
    }
}

private struct ProjectLifecycleRemovalError: LocalizedError {
    let operationError: Error

    var errorDescription: String? {
        "The Skill source operation failed: \(operationError.localizedDescription) "
            + "Collection membership was restored, but Project links already cleaned were "
            + "not recreated automatically. Review the preview and use Reapply All."
    }
}

private struct QueuedSkillDeletion {
    let skill: Skill
    let useTrash: Bool
}

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale
    @Query private var skillRecords: [SkillRecord]
    @Query(sort: \CollectionRecord.sortOrder) private var collectionRecords: [CollectionRecord]
    @Query private var boundProjectRecords: [BoundProjectRecord]
    @Query private var projectBindingRecords: [ProjectCollectionBindingRecord]
    @Query private var managedProjectLinkRecords: [ManagedProjectLinkRecord]
    @AppStorage(AppSettings.descriptionLanguageModeKey) private var descriptionLanguageMode = DescriptionLanguageMode.system.rawValue
    @AppStorage(AppSettings.manualDescriptionLocaleKey) private var manualDescriptionLocale = ""

    @State private var store = SkillStore()
    @State private var selectedFilter: SidebarFilter = .controlCenter
    @State private var selectedSkill: Skill? = nil
    @State private var selectedAgentDoc: AgentDoc? = nil
    @State private var selectedConflict: SkillConflict? = nil
    @State private var selectedDiscoverSkillID: String? = nil
    @State private var pendingDiscoverTrySkill: DiscoverSkill? = nil
    @State private var pendingDiscoverInstallSkill: DiscoverSkill? = nil
    @State private var pendingCollectionSkill: Skill? = nil
    @State private var isNewAgentDocPresented = false
    @State private var isAgentDocTargetsPresented = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isProjectPickerPresented = false
    @State private var pendingProjectLifecycle: PendingProjectLifecycleAction?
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
        .preferredColorScheme(uiStateMatrixPreferredColorScheme)
        .onChange(of: selectedFilter) {
            selectedSkill = nil
            selectedAgentDoc = nil
            selectedDiscoverSkillID = nil
            selectedConflict = nil
        }
        .fileImporter(
            isPresented: $isProjectPickerPresented,
            allowedContentTypes: [.folder]
        ) { result in
            guard !usesUIStateMatrixFixture else { return }
            if case .success(let url) = result {
                Task { await store.openProject(url: url) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    isProjectPickerPresented = true
                } label: {
                    Label("Open Project", systemImage: "folder.badge.plus")
                }
                .disabled(usesUIStateMatrixFixture)
                .help("Open a project folder to scan for local skills")
            }

            ToolbarItem(placement: .primaryAction) {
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
                .disabled(projectBindingRecords.isEmpty && managedProjectLinkRecords.isEmpty)
                .help("Preview explicit Project Binding changes")
            }

        }
        .sheet(item: $pendingDiscoverInstallSkill) { skill in
            DiscoverInstallToAgentView(skill: skill) { agentIDs in
                await store.installDiscoverSkill(skill, agentIDs: agentIDs)
            }
        }
        .sheet(item: $pendingDiscoverTrySkill) { skill in
            DiscoverTryView(skill: skill) {
                pendingDiscoverTrySkill = nil
                pendingDiscoverInstallSkill = skill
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
        .sheet(item: $pendingCollectionSkill) { skill in
            CollectionPickerSheet(
                collections: collectionRecords,
                onPick: { collection in
                    if !collection.memberSkillIDs.contains(where: {
                        CollectionSupport.memberID($0, matches: skill, skills: store.skills)
                    }) {
                        requestCollectionMemberChange(
                            collection,
                            desiredMemberSkillIDs: collection.memberSkillIDs
                                + [skill.persistenceID]
                        )
                    }
                },
                onCreate: { name in
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    let record = CollectionRecord(
                        name: trimmed,
                        sortOrder: collectionRecords.count,
                        memberSkillIDs: [skill.persistenceID]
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
        .task {
            #if DEBUG
            if usesUIStateMatrixFixture {
                seedUIStateMatrixFixture()
                return
            }
            #endif
            async let skills: Void = store.reloadSkills()
            async let discover: Void = store.reloadDiscoverableSkillsDirectory()
            _ = await (skills, discover)
            reconcileCollectionMemberIDs()
            refreshCollectionMountStatuses()
            store.merge(records: skillRecords)
            store.startDiscoverDirectoryRefreshLoop()
            store.startWatchingSkillDirectories()
        }
        .onChange(of: skillRecords) {
            guard !usesUIStateMatrixFixture else { return }
            store.merge(records: skillRecords)
        }
        .onChange(of: collectionRecords) {
            refreshCollectionMountStatuses()
        }
        .onChange(of: store.skills) {
            guard !usesUIStateMatrixFixture else { return }
            // 文件 watcher 重扫 / ⌘R 后重算状态灯(如 link 被手动删掉 → 黄灯)
            reconcileCollectionMemberIDs()
            refreshCollectionMountStatuses()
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
        let projectNames = Dictionary(uniqueKeysWithValues: boundProjectRecords.map {
            ($0.id, URL(fileURLWithPath: $0.path).lastPathComponent)
        })
        switch action {
        case let .members(collectionName, preview):
            ProjectBindingLifecyclePreviewSheet(
                title: "Apply Collection Changes?",
                message: "“\(collectionName)” changed. Apply the new membership to \(preview.affectedProjectIDs.count) bound project(s), or save it for later Reapply.",
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: "Apply to \(preview.affectedProjectIDs.count) Projects",
                secondaryTitle: "Later",
                onPrimary: { applyMemberChange(preview, choice: .apply) },
                onSecondary: { applyMemberChange(preview, choice: .later) },
                unownedLinkPreview: prepareUnownedLinkRemoval,
                onRemoveUnownedLink: removeUnownedLink
            )
        case let .removeBindings(title, preview):
            ProjectBindingLifecyclePreviewSheet(
                title: "Unbind Project Collection?",
                message: "Unbinding \(title) removes only Skills Manager-owned Project links. Changed, inaccessible, or unowned items keep the Binding for retry.",
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: "Clean Up and Unbind",
                secondaryTitle: preview.candidateLedgerIDs.isEmpty
                    ? "Forget Binding and Leave Files Unmanaged"
                    : "Forget Binding and Leave \(preview.candidateLedgerIDs.count) Unresolved Record(s)",
                primaryIsDestructive: true,
                secondaryIsDestructive: true,
                onPrimary: { removeBindings(preview, forceForget: false) },
                onSecondary: { removeBindings(preview, forceForget: true) },
                unownedLinkPreview: prepareUnownedLinkRemoval,
                onRemoveUnownedLink: removeUnownedLink
            )
        case let .deleteCollection(collectionName, preview, unmountFirst):
            ProjectBindingLifecyclePreviewSheet(
                title: "Delete Collection?",
                message: "Deleting “\(collectionName)” removes only Skills Manager-owned Project links\(unmountFirst ? " and its current global Mount links" : ""). Any inaccessible or changed links keep the Collection by default.",
                changeSet: preview.removal.changeSet,
                projectNames: projectNames,
                primaryTitle: "Clean Up and Delete",
                secondaryTitle: preview.removal.candidateLedgerIDs.isEmpty
                    ? "Delete Anyway and Leave Files Unmanaged"
                    : "Delete Anyway and Leave \(preview.removal.candidateLedgerIDs.count) Unresolved Record(s)",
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
            )
        case let .deleteSkill(skill, preview, useTrash):
            ProjectBindingLifecyclePreviewSheet(
                title: useTrash ? "Move Skill to Trash?" : "Delete Library Skill?",
                message: "“\(skill.displayName)” belongs to \(preview.affectedCollectionIDs.count) Collection(s) and \(preview.affectedProjectIDs.count) bound project(s). Project links are cleaned before the Skill source is removed.",
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: useTrash ? "Clean Up and Move to Trash" : "Clean Up and Delete",
                secondaryTitle: preview.candidateLedgerIDs.isEmpty
                    ? "Delete Anyway and Leave Files Unmanaged"
                    : "Delete Anyway and Leave \(preview.candidateLedgerIDs.count) Unresolved Record(s)",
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
                title: "Retry Unresolved Links?",
                message: "Retries only the exact unresolved records shown here. Every path and raw target is checked again before a filesystem change.",
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: "Retry Unresolved Links",
                onPrimary: { retryDebt(preview) },
                unownedLinkPreview: prepareUnownedLinkRemoval,
                onRemoveUnownedLink: removeUnownedLink
            )
        case let .dismissDebt(preview):
            ProjectBindingLifecyclePreviewSheet(
                title: "Dismiss Unresolved Link Records?",
                message: "This forgets only the exact Skills Manager ledger records shown here. Files on disk are not removed and will no longer be managed.",
                changeSet: debtDismissalChangeSet(preview),
                projectNames: projectNames,
                primaryTitle: "Dismiss Records",
                primaryIsDestructive: true,
                onPrimary: { dismissDebt(preview) }
            )
        case let .reapply(preview):
            ProjectBindingLifecyclePreviewSheet(
                title: "Reapply Project Bindings?",
                message: "Creates missing managed links and retargets owned links. Stale links and unowned objects are not removed.",
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: "Reapply All",
                onPrimary: { executeBatch(preview) },
                unownedLinkPreview: prepareUnownedLinkRemoval,
                onRemoveUnownedLink: removeUnownedLink
            )
        case let .cleanStale(preview):
            ProjectBindingLifecyclePreviewSheet(
                title: "Clean Stale Project Links?",
                message: "Removes only links recorded in the Skills Manager ledger whose exact raw targets still match. Unowned links and unresolved debt are left untouched.",
                changeSet: preview.changeSet,
                projectNames: projectNames,
                primaryTitle: "Clean Stale Links",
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
                primaryColumn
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
            discoverableCount: store.discoverableSkillTotal,
            projectSkillCount: store.projectSkills.count,
            agentDocCount: store.agentDocs.count,
            conflictCount: store.conflicts.count,
            currentProjectURL: store.currentProjectURL,
            showsOnlyControlCenter: usesUIStateMatrixFixture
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
                onOpen: { selectedFilter = .collection($0.id, name: $0.name) },
                onCreate: { name in createCollection(name: name) },
                onToggleAgent: { collection, agentID, mount in
                    _ = setMounted(collection: collection, agentID: agentID, mount: mount)
                },
                onReapply: { collection, agentID in
                    _ = setMounted(collection: collection, agentID: agentID, mount: true)
                },
                onRename: { collection, name in
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { collection.name = trimmed }
                },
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
                onInstall: { entry in pendingDiscoverInstallSkill = entry },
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
                onPromote: { skill in await store.promoteSkill(skill) }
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
                selectedSkill: $selectedSkill,
                onToggleAgent: { agentID, mount in
                    _ = setMounted(collection: collection, agentID: agentID, mount: mount)
                },
                onReapply: { agentID in
                    _ = setMounted(collection: collection, agentID: agentID, mount: true)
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
                onToggleStar: { skill in toggleStar(for: skill) }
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
                onAddToCollection: { skill in pendingCollectionSkill = skill }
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
                isInstalling: selectedDiscoverSkill.map { store.isInstallingDiscoverSkill($0) } ?? false,
                installActivities: store.orderedDiscoverInstallActivities(prioritizing: selectedDiscoverSkillID),
                isTranslatingDescriptions: store.isTranslatingDescriptions,
                onLoadDetail: { entry in await store.loadDiscoverSkillDetail(entry) },
                onTry: { entry in
                    await store.loadDiscoverSkillDetail(entry)
                    pendingDiscoverTrySkill = store.discoverableSkillDetails[entry.id] ?? entry
                },
                onInstall: { entry in pendingDiscoverInstallSkill = entry },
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
                }
            )
        }
    }

    // MARK: - Collections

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
            if let report = result.executionReport,
               ProjectBindingService.lifecycleExecutionNeedsAttention(report) {
                store.errorMessage = "The member change was saved, but some Project links still need Reapply."
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }

    private func deleteCollection(
        _ preview: ProjectCollectionDeletionPreview,
        unmountFirst: Bool,
        forceForget: Bool
    ) {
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
                let allUnmounted = Array(collection.mountedAgentIDs)
                    .map { agentID in
                        setMounted(collection: collection, agentID: agentID, mount: false)
                    }
                    .allSatisfy { $0 }
                guard allUnmounted else {
                    store.errorMessage = "Collection links could not all be unmounted. The Collection was kept so you can retry."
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
                    store.errorMessage = "Project cleanup is incomplete. The Collection and its Bindings were kept. Retry, or explicitly leave unresolved-link debt."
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
                    store.errorMessage = "Project cleanup is incomplete. The Library Skill and Collection memberships were kept."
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
        do {
            let result = try ProjectBindingService.executeBatchLifecycle(
                preview,
                modelContext: modelContext,
                skills: { store.skills },
                compatibility: try projectBindingCompatibility()
            )
            pendingProjectLifecycle = nil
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
                store.errorMessage = "Some Project Binding changes could not be completed. The remaining items are still visible for retry."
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
                store.errorMessage = "Project cleanup is incomplete. The Binding was kept so you can retry."
                return
            }
            pendingProjectLifecycle = nil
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
                store.errorMessage = "Some unresolved links still need attention. Their ledger records were kept for retry."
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
            store.errorMessage = "The unowned link preview is incomplete. Refresh Project Bindings and try again."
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
                store.errorMessage = "The unowned link changed after preview. Refresh Project Bindings and try again."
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
                store.errorMessage = "The unowned link was not removed: \(String(describing: reason))."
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
            ?? "Missing Project"
        let collection = collectionRecords.first { $0.id == binding.collectionID }?.name
            ?? "Missing Collection"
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

    private func createCollection(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let record = CollectionRecord(name: trimmed, sortOrder: collectionRecords.count)
        modelContext.insert(record)
        refreshCollectionMountStatuses()
    }

    /// 挂载/卸载 组→agent:先执行磁盘操作,再更新装载意图,最后刷新扫描与状态灯。
    @discardableResult
    private func setMounted(
        collection: CollectionRecord,
        agentID: String,
        mount: Bool
    ) -> Bool {
        #if DEBUG
        if usesUIStateMatrixFixture {
            setUIStateMatrixFixtureMounted(collection: collection, agentID: agentID, mount: mount)
            return true
        }
        #endif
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
            let protectedIDs = CollectionSupport.protectedMountedMemberIDs(
                excluding: collection,
                agentID: agentID,
                collections: collectionRecords,
                skills: store.skills
            )
            let protected = resolution.members.filter { protectedIDs.contains($0.persistenceID) }
            let unmountable = resolution.members.filter { !protectedIDs.contains($0.persistenceID) }
            let unmountReport = ActivationService.unmount(skills: unmountable, agentSkillsDir: dir)
            var report = unmountReport
            report.skipped.append(contentsOf: resolution.missingIDs.map {
                .init(skillID: $0, reason: ActivationService.missingLibraryMemberReason)
            })
            report.skipped.append(contentsOf: protected.map {
                .init(skillID: $0.persistenceID, reason: ActivationService.sharedCollectionReferenceReason)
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
        store.refreshMountStatuses(collections: collectionRecords)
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

        selectedFilter = .controlCenter
        applyUIStateMatrixFixtureStatuses(collections: collections)
        if arguments.contains("--ui-state-matrix-project-lifecycle") {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                pendingProjectLifecycle = .reapply(Self.projectLifecycleUIFixture())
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
    #endif
}

private struct ProjectBindingLifecyclePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pendingUnownedRemoval: ProjectUnownedLinkRemovalPreview?

    let title: String
    let message: String
    let changeSet: ProjectBindingChangeSet
    let projectNames: [UUID: String]
    let primaryTitle: String
    var secondaryTitle: String? = nil
    var primaryIsDestructive = false
    var secondaryIsDestructive = false
    let onPrimary: () -> Void
    var onSecondary: (() -> Void)? = nil
    var unownedLinkPreview: ((ProjectBindingConflict) -> ProjectUnownedLinkRemovalPreview?)? = nil
    var onRemoveUnownedLink: ((ProjectUnownedLinkRemovalPreview) -> Void)? = nil

    private var projectIDs: [UUID] {
        let values = changeSet.linksToCreate.map(\.key.projectID)
            + changeSet.linksToRemove.map(\.projectID)
            + changeSet.linksToRetarget.map(\.key.projectID)
            + changeSet.unavailableProjects.map(\.projectID)
            + changeSet.unresolvedOwnedLinks.map(\.projectID)
            + changeSet.conflicts.compactMap(\.projectID)
            + changeSet.gitExcludeProbes.map(\.projectID)
        return Array(Set(values)).sorted { lhs, rhs in
            projectLabel(lhs) < projectLabel(rhs)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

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
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }
                    Spacer()
                    if let secondaryTitle, let onSecondary {
                        if secondaryIsDestructive {
                            Button(secondaryTitle, role: .destructive, action: onSecondary)
                        } else {
                            Button(secondaryTitle, action: onSecondary)
                        }
                    }
                    if primaryIsDestructive {
                        Button(primaryTitle, role: .destructive, action: onPrimary)
                            .keyboardShortcut(.defaultAction)
                    } else {
                        Button(primaryTitle, action: onPrimary)
                            .keyboardShortcut(.defaultAction)
                    }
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
        projectNames[id] ?? "Project \(id.uuidString.prefix(8))"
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
        return "Create \(createCount) · Retarget \(retargetCount) · Remove \(removeCount) · Attention \(attentionCount)"
    }

    private func details(for projectID: UUID) -> [String] {
        var details = changeSet.linksToCreate.filter {
            $0.key.projectID == projectID
        }.map { "Create \($0.linkPath)" }
        details += changeSet.linksToRetarget.filter {
            $0.key.projectID == projectID
        }.map { "Retarget \($0.linkPath)" }
        details += changeSet.linksToRemove.filter {
            $0.projectID == projectID
        }.map { "Remove owned link \($0.linkPath)" }
        details += changeSet.unavailableProjects.filter {
            $0.projectID == projectID
        }.map { "Project unavailable: \(String(describing: $0.reason))" }
        details += changeSet.unresolvedOwnedLinks.filter {
            $0.projectID == projectID
        }.map { "Unresolved owned link: \($0.linkPath)" }
        details += changeSet.conflicts.filter {
            $0.projectID == projectID
        }.map { "Conflict: \(String(describing: $0.kind))" }
        details += changeSet.gitExcludeProbes.filter {
            $0.projectID == projectID
                && ProjectBindingService.gitExcludeNeedsAttention($0.state)
        }.map { "Git exclude: \(String(describing: $0.state))" }
        return details.isEmpty ? ["No filesystem operation is required."] : details
    }

    private func unownedConflicts(for projectID: UUID) -> [ProjectBindingConflict] {
        changeSet.conflicts.filter {
            $0.projectID == projectID && $0.kind == .unownedCanonicalLink
        }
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
