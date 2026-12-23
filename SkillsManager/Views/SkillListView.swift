import SwiftUI
import AppKit

/// Whether deleting a Skill needs the project cleanup preview. When it does, that preview is the
/// only confirmation, so the list skips its own alert.
private struct SkillDeletionNeedsPreviewKey: EnvironmentKey {
    static let defaultValue: @MainActor (Skill) -> Bool = { _ in false }
}

/// Search text shared by every Skill list, so it survives moving between All Skills,
/// a Collection and an agent.
private struct SharedSkillSearchTextKey: EnvironmentKey {
    static let defaultValue: Binding<String>? = nil
}

extension EnvironmentValues {
    var skillDeletionNeedsPreview: @MainActor (Skill) -> Bool {
        get { self[SkillDeletionNeedsPreviewKey.self] }
        set { self[SkillDeletionNeedsPreviewKey.self] = newValue }
    }

    var sharedSkillSearchText: Binding<String>? {
        get { self[SharedSkillSearchTextKey.self] }
        set { self[SharedSkillSearchTextKey.self] = newValue }
    }
}

/// ⌘F puts the cursor in the toolbar search field. `searchFocused` needs macOS 15; on 14 the
/// shortcut does nothing.
struct SearchFieldShortcut: ViewModifier {
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .searchFocused($isFocused)
                .background {
                    Button("Find") { isFocused = true }
                        .keyboardShortcut("f", modifiers: .command)
                        .opacity(0)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
        } else {
            content
        }
    }
}

struct SkillListView: View {
    let skills: [Skill]
    let filter: SidebarFilter
    var memberIDs: Set<String>? = nil  // filter == .collection 时的成员白名单;nil 视为空
    @Binding var selectedSkill: Skill?
    let onInstall: (Skill) async -> Void
    let onUninstall: (Skill) async -> Void
    var onMoveToTrash: (Skill) async -> Void = { _ in }
    let onToggleStar: (Skill) -> Void
    var onAddToCollection: ((Skill) -> Void)? = nil
    var onRemoveFromCollection: ((Skill) -> Void)? = nil
    var onAddSelectionToCollection: (([Skill]) -> Void)? = nil

    @State private var listSelection: Set<Skill> = []
    @State private var searchQuery = SkillSearchQuery()
    /// Confirmed here, not in the row: an alert attached to a `List` row never appears on macOS 27.
    @State private var pendingRemoval: Skill?
    @Environment(\.skillDeletionNeedsPreview) private var deletionNeedsPreview
    @Environment(\.sharedSkillSearchText) private var sharedSearchText

    private var scopedSkills: [Skill] {
        switch filter {
        case .controlCenter, .discover, .project, .agentDocs, .conflicts:
            return []
        case .all:
            return skills
        case .installed:
            return skills.filter { $0.installState == .installed }
        case .starred:
            return skills.filter { $0.isStarred }
        case .trial:
            return skills.filter { $0.installState == .trial }
        case .agent(let name):
            return skills.filter { $0.compatibleAgents.contains(name) }
        case .source(let name):
            return skills.filter { skill in
                switch skill.source {
                case .local: name.lowercased() == "local"
                case .openClaw: name.lowercased() == "openclaw"
                case .symlinked: name.lowercased() == "symlinked"
                case .plugin(let pluginSource, _): pluginSource.lowercased() == name.lowercased()
                case .projectLocal: false
                }
            }
        case .collection:
            return skills.filter { memberIDs?.contains($0.id) ?? false }
        }
    }

    private var visibleSkills: [Skill] {
        SkillSearch.results(in: scopedSkills, query: searchQuery)
    }

    private var duplicateNames: Set<String> {
        Set(Dictionary(grouping: skills, by: \.name).filter { $0.value.count > 1 }.keys)
    }

    private var sourceOptions: [String] {
        Set(scopedSkills.map(SkillSearch.sourceName(for:))).sorted()
    }

    private var agentOptions: [String] {
        Set(scopedSkills.flatMap(\.compatibleAgents)).sorted()
    }

    private var batchRemovableSkills: [Skill] {
        listSelection.filter { skill in
            skill.installState == InstallState.installed && !skill.canMoveToTrash
        }
    }

    var body: some View {
        // Searched once per update instead of once per use below.
        let visibleSkills = visibleSkills
        let scopedSkills = scopedSkills
        VStack(spacing: 0) {
            SkillFilterBar(
                query: $searchQuery,
                resultCount: visibleSkills.count,
                totalCount: scopedSkills.count,
                sources: sourceOptions,
                agents: agentOptions
            )

            Divider()

            if visibleSkills.isEmpty {
                if scopedSkills.isEmpty {
                    ContentUnavailableView(
                        "No Skills",
                        systemImage: "tray",
                        description: Text("There are no skills in this view yet.")
                    )
                } else {
                    ContentUnavailableView {
                        Label("No Results", systemImage: "magnifyingglass")
                    } description: {
                        Text("No skills match the current search and filters.")
                    } actions: {
                        Button("Clear Search and Filters") {
                            searchQuery = SkillSearchQuery()
                        }
                    }
                }
            } else {
                List(selection: $listSelection) {
                    ForEach(visibleSkills) { skill in
                        row(for: skill)
                    }
                }
                .listStyle(.plain)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if listSelection.count > 1 {
                        BatchActionBar(
                            selection: listSelection,
                            onInstall: {
                                let batch = Array(listSelection)
                                listSelection = []
                                Task { await installBatch(batch) }
                            },
                            onUninstall: {
                                let batch = batchRemovableSkills
                                listSelection = []
                                Task { await uninstallBatch(batch) }
                            },
                            onDeselect: { listSelection = [] },
                            onAddToCollection: onAddSelectionToCollection.map { action in
                                {
                                    let batch = listSelection.sorted { $0.displayName < $1.displayName }
                                    listSelection = []
                                    action(batch)
                                }
                            }
                        )
                    }
                }
            }
        }
        .navigationTitle(filter.title)
        .frame(minWidth: 260)
        .searchable(text: $searchQuery.text, prompt: "Search names, descriptions, tags, agents")
        .modifier(SearchFieldShortcut())
        .onAppear {
            if let sharedSearchText, searchQuery.text != sharedSearchText.wrappedValue {
                searchQuery.text = sharedSearchText.wrappedValue
            }
        }
        .onChange(of: searchQuery.text) {
            sharedSearchText?.wrappedValue = searchQuery.text
        }
        // Sync single-selection → detail panel
        .onChange(of: listSelection) {
            selectedSkill = listSelection.count == 1 ? listSelection.first : nil
        }
        // Clear selection when filter changes
        .onChange(of: filter) {
            listSelection = []
            searchQuery.clearFilters()
        }
        .onChange(of: visibleSkills.map(\.id)) {
            let visibleIDs = Set(visibleSkills.map(\.id))
            listSelection = listSelection.filter { visibleIDs.contains($0.id) }
        }
        .alert(
            pendingRemoval?.removalConfirmationTitle ?? "",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            presenting: pendingRemoval
        ) { skill in
            Button("Cancel", role: .cancel) {}
            if skill.canMoveToTrash {
                Button("Move to Trash", role: .destructive) { Task { await onMoveToTrash(skill) } }
            } else {
                Button(skill.removalTitle, role: .destructive) { Task { await onUninstall(skill) } }
            }
        } message: { skill in
            Text(skill.removalConfirmationMessage)
        }
    }

    private func requestRemoval(_ skill: Skill) {
        guard deletionNeedsPreview(skill) else {
            pendingRemoval = skill
            return
        }
        Task {
            if skill.canMoveToTrash { await onMoveToTrash(skill) } else { await onUninstall(skill) }
        }
    }

    // MARK: - Batch helpers

    private func row(for skill: Skill) -> some View {
        SkillRow(
            skill: skill,
            showsLocation: duplicateNames.contains(skill.name),
            onInstall: { Task { await onInstall(skill) } },
            onRequestRemoval: { requestRemoval(skill) },
            onToggleStar: { onToggleStar(skill) },
            onAddToCollection: onAddToCollection.map { callback in
                { callback(skill) }
            },
            onRemoveFromCollection: onRemoveFromCollection.map { callback in
                { callback(skill) }
            }
        )
        .tag(skill)
    }

    private func installBatch(_ batch: [Skill]) async {
        for skill in batch { await onInstall(skill) }
    }

    private func uninstallBatch(_ batch: [Skill]) async {
        for skill in batch { await onUninstall(skill) }
    }
}

// MARK: - Search and filters

private struct SkillFilterBar: View {
    @Binding var query: SkillSearchQuery
    let resultCount: Int
    let totalCount: Int
    let sources: [String]
    let agents: [String]

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                Picker("Status", selection: $query.installState) {
                    Text("Any Status").tag(nil as InstallState?)
                    ForEach(InstallState.allCases, id: \.rawValue) { state in
                        Text(state.filterTitle).tag(state as InstallState?)
                    }
                }

                Picker("Source", selection: $query.source) {
                    Text("Any Source").tag(nil as String?)
                    ForEach(sources, id: \.self) { source in
                        Text(source).tag(source as String?)
                    }
                }

                Picker("Agent", selection: $query.agent) {
                    Text("Any Agent").tag(nil as String?)
                    ForEach(agents, id: \.self) { agent in
                        Text(agent).tag(agent as String?)
                    }
                }

                Divider()
                Toggle("Starred Only", isOn: $query.starredOnly)

                if query.activeFilterCount > 0 {
                    Divider()
                    Button("Clear Filters") { query.clearFilters() }
                }
            } label: {
                Label(
                    query.activeFilterCount == 0 ? String(localized: "Filter") : String(localized: "Filters (\(query.activeFilterCount))"),
                    systemImage: "line.3.horizontal.decrease.circle"
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Filter by status, source, agent, or starred state")

            Text(resultCount == totalCount ? String(localized: "\(totalCount) skills") : String(localized: "\(resultCount) of \(totalCount)"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer(minLength: 8)

            if query.activeFilterCount > 0 {
                Button("Clear") { query.clearFilters() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private extension InstallState {
    var filterTitle: String {
        switch self {
        case .installed: String(localized: "Installed")
        case .trial: String(localized: "Trial")
        case .notInstalled: String(localized: "Not Installed")
        }
    }
}

// MARK: - Batch action bar

private struct BatchActionBar: View {
    let selection: Set<Skill>
    let onInstall: () -> Void
    let onUninstall: () -> Void
    let onDeselect: () -> Void
    var onAddToCollection: (() -> Void)? = nil
    @State private var isConfirmingRemoval = false

    private var hasInstallable: Bool { selection.contains { $0.installState != .installed } }
    private var removableCount: Int {
        selection.count { $0.installState == .installed && !$0.canMoveToTrash }
    }

    var body: some View {
        HStack(spacing: 10) {
            Text("\(selection.count) selected")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            if let onAddToCollection {
                Button("Add to Collection…", action: onAddToCollection)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            if hasInstallable {
                Button("Install") { onInstall() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            if removableCount > 0 {
                Button("Delete \(removableCount)…") { isConfirmingRemoval = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(ConsoleTheme.destructive)
            }
            Button("Deselect") { onDeselect() }
                .buttonStyle(.plain)
                .controlSize(.small)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .alert("Delete \(removableCount) Skills from Library?", isPresented: $isConfirmingRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive, action: onUninstall)
        } message: {
            Text("Each skill will be deleted through its detected lifecycle provider. External files that require separate Trash confirmation are excluded.")
        }
    }
}

// MARK: - Row

private struct SkillRow: View {
    let skill: Skill
    /// Another row has the same name: show the folder so the two can be told apart.
    var showsLocation = false
    let onInstall: () -> Void
    let onRequestRemoval: () -> Void
    let onToggleStar: () -> Void
    var onAddToCollection: (() -> Void)? = nil
    var onRemoveFromCollection: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var starBounceCount = 0

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(skill.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)

                    if skill.isDescriptionTranslated {
                        Image(systemName: "globe")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help("Translated description")
                    }
                }

                if !skill.description.isEmpty {
                    Text(skill.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 5) {
                    if showsLocation {
                        Text(skill.folderLabel)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .help(skill.directoryPath.path)
                        Text(verbatim: "·")
                    }
                    Text(SkillSearch.sourceName(for: skill))
                    Text(verbatim: "·")
                    Label(skill.installState.filterTitle, systemImage: installStateIcon)
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button {
                if !reduceMotion {
                    starBounceCount += 1
                }
                onToggleStar()
            } label: {
                Image(systemName: skill.isStarred ? "star.fill" : "star")
                    .symbolEffect(.bounce, value: starBounceCount)
            }
            .buttonStyle(.plain)
            .foregroundStyle(skill.isStarred ? ConsoleTheme.starGold : Color.secondary)
            .accessibilityLabel(skill.isStarred ? String(localized: "Unstar \(skill.displayName)") : String(localized: "Star \(skill.displayName)"))
            .help(skill.isStarred ? String(localized: "Unstar") : String(localized: "Star"))

            Menu {
                actionMenuItems
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 18, height: 18)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("More actions for \(skill.displayName)")
            .help("More actions")
        }
        .padding(.vertical, 5)
        .contentShape(.rect)
        .contextMenu {
            actionMenuItems
        }
    }

    @ViewBuilder
    private var actionMenuItems: some View {
        Button(skill.isStarred ? String(localized: "Unstar") : String(localized: "Star")) { onToggleStar() }
        if let onAddToCollection {
            Button("Add to Collection…", action: onAddToCollection)
        }
        if let onRemoveFromCollection {
            Button("Remove from Collection", role: .destructive, action: onRemoveFromCollection)
        }
        Divider()
        switch skill.installState {
        case .notInstalled:
            Button("Install") { onInstall() }
        case .installed:
            removalAction
        case .trial:
            Button("Keep") { onInstall() }
            removalAction
        }
        Divider()
        Button("Copy ID") { copyToPasteboard(skill.id) }
        Button("Show in Finder") { showSkillInFinder(skill) }
        Button("Copy Path") { copyToPasteboard(skill.directoryPath.standardizedFileURL.path) }
    }

    @ViewBuilder
    private var removalAction: some View {
        if skill.canMoveToTrash {
            Button("Move to Trash…", role: .destructive, action: onRequestRemoval)
        } else {
            Button("\(skill.removalTitle)…", role: .destructive, action: onRequestRemoval)
        }
    }

    private var installStateIcon: String {
        switch skill.installState {
        case .installed: "checkmark.circle"
        case .trial: "clock"
        case .notInstalled: "circle.dashed"
        }
    }
}

// MARK: - Removal text

extension Skill {
    var removalTitle: String {
        if installState == .trial { return String(localized: "Discard") }
        return switch provenance.provider {
        case .skillsCLI: String(localized: "Remove via Skills CLI")
        case .skillsManager: String(localized: "Delete from Library")
        case .manual: String(localized: "Uninstall")
        case .plugin: String(localized: "Move Plugin Cache to Trash")
        case .openClaw: String(localized: "Move OpenClaw Skill to Trash")
        }
    }

    var removalConfirmationTitle: String {
        canMoveToTrash
            ? String(localized: "Move “\(displayName)” to Trash?")
            : removalQuestion
    }

    /// A whole question per action: word order differs between languages.
    private var removalQuestion: String {
        if installState == .trial { return String(localized: "Discard “\(displayName)”?") }
        return switch provenance.provider {
        case .skillsCLI: String(localized: "Remove “\(displayName)” via Skills CLI?")
        case .skillsManager: String(localized: "Delete “\(displayName)” from the Library?")
        case .manual: String(localized: "Uninstall “\(displayName)”?")
        case .plugin, .openClaw: String(localized: "Move “\(displayName)” to Trash?")
        }
    }

    var removalConfirmationMessage: String {
        if canMoveToTrash {
            return String(localized: "This moves \(trashTargetURL.path) to Trash. Links to this skill from other agents may stop working.")
        }
        return switch provenance.provider {
        case .skillsCLI:
            String(localized: "Skills Manager will ask Skills CLI to remove this skill, then rescan every agent location.")
        case .skillsManager:
            String(localized: "This permanently deletes the canonical Library copy and removes its managed links from agents. Collection unmounting does not delete the Library copy.")
        case .manual:
            String(localized: "This removes the current installation.")
        case .plugin:
            String(localized: "This moves the cached plugin skill to Trash. Reinstalling or refreshing the plugin may restore it.")
        case .openClaw:
            String(localized: "This moves the OpenClaw skill from its current location to Trash.")
        }
    }
}

private func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

private func showSkillInFinder(_ skill: Skill) {
    NSWorkspace.shared.activateFileViewerSelecting([skill.directoryPath.standardizedFileURL])
}

#if DEBUG
#Preview {
    @Previewable @State var selected: Skill? = nil
    SkillListView(
        skills: Skill.mockSkills,
        filter: .all,
        selectedSkill: $selected,
        onInstall: { _ in },
        onUninstall: { _ in },
        onMoveToTrash: { _ in },
        onToggleStar: { _ in }
    )
    .frame(width: 300, height: 500)
}
#endif

extension Skill {
    /// The folder that holds this Skill, with the home folder as `~`.
    var folderLabel: String {
        let parent = directoryPath.deletingLastPathComponent().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return parent.hasPrefix(home) ? "~" + parent.dropFirst(home.count) : parent
    }
}
