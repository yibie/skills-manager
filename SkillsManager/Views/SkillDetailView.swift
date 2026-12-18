import SwiftUI
import AppKit
import MarkdownView

struct SkillDetailView: View {
    let skill: Skill?
    var isTranslatingDescription = false
    var onToggleStar: () -> Void = {}
    var onPromote: (Skill) async -> Void = { _ in }
    var onInstallToAgent: (Skill, [String]) async -> Void = { _, _ in }
    var onUpdate: (Skill) async -> Void = { _ in }
    var onTranslate: (Skill) async -> Void = { _ in }
    /// Opens the Import panel with this Skill selected. Shown only outside the library.
    var onImportToLibrary: ((Skill) -> Void)? = nil
    /// Where the selected Skill is in use, and the actions that change it.
    var usage: SkillUsage = .empty
    var onOpenCollection: (UUID) -> Void = { _ in }
    var onAddToCollection: ((Skill) -> Void)? = nil
    var onRemove: ((Skill) -> Void)? = nil

    var body: some View {
        Group {
            if let skill {
                DetailContent(
                    skill: skill,
                    isTranslatingDescription: isTranslatingDescription,
                    onToggleStar: onToggleStar,
                    // Fire-and-forget tasks: errors surface via SkillStore.errorMessage, not thrown here.
                    onPromote: { Task { await onPromote(skill) } },
                    onInstallToAgent: { agentIDs in Task { await onInstallToAgent(skill, agentIDs) } },
                    onUpdate: { Task { await onUpdate(skill) } },
                    onTranslate: { Task { await onTranslate(skill) } },
                    onImportToLibrary: skill.storeRoot == .library ? nil : onImportToLibrary.map { action in { action(skill) } },
                    usage: usage,
                    onOpenCollection: onOpenCollection,
                    onAddToCollection: onAddToCollection.map { action in { action(skill) } },
                    onRemove: onRemove.map { action in { action(skill) } }
                )
            } else {
                placeholder
            }
        }
        .frame(minWidth: 320)
    }

    private var placeholder: some View {
        ContentUnavailableView(
            "Select a Skill",
            systemImage: "square.grid.2x2",
            description: Text("Choose a skill from the list to view its details.")
        )
    }
}

/// Where a Skill is in use: its Collections, the agents that load it, the projects bound to it.
struct SkillUsage: Equatable {
    struct CollectionRef: Equatable { let id: UUID; let name: String }
    var collections: [CollectionRef] = []
    /// Agents a containing Collection is mounted to, by display name.
    var agentNames: [String] = []
    var projectNames: [String] = []
    static let empty = SkillUsage()
}

// MARK: - Detail content (extracted to keep body simple)

private struct DetailContent: View {
    let skill: Skill
    let isTranslatingDescription: Bool
    let onToggleStar: () -> Void
    let onPromote: () -> Void
    let onInstallToAgent: ([String]) -> Void
    let onUpdate: () -> Void
    let onTranslate: () -> Void
    var onImportToLibrary: (() -> Void)? = nil
    var usage: SkillUsage = .empty
    var onOpenCollection: (UUID) -> Void = { _ in }
    var onAddToCollection: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil

    @State private var showInstallToAgent = false

    private var renderedMarkdownContent: String {
        SkillParser.parse(content: skill.markdownContent)
            .body
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if !renderedMarkdownContent.isEmpty {
                    Divider()
                    markdownBody
                }
            }
            .padding(20)
        }
        .sheet(isPresented: $showInstallToAgent) {
            InstallToAgentView(skill: skill, onInstall: onInstallToAgent)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 16) {
                Text(skill.displayName)
                    .font(.title2)
                    .bold()
                    .textSelection(.enabled)

                Spacer(minLength: 12)

                metaRow
            }

            usageRows

            if !skill.description.isEmpty {
                Text(skill.description)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            actionRow
        }
    }

    private var openInEditorButton: some View {
        Button {
            NSWorkspace.shared.open(skill.filePath)
        } label: {
            Label("Open in Editor", systemImage: "square.and.pencil")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: Meta row

    private var metaRow: some View {
        FlowLayout(hSpacing: 6, vSpacing: 6) {
            if let version = skill.version {
                SkillMetaBadge(text: "v\(version)")
            }
            if skill.isDescriptionTranslated {
                SkillMetaBadge(text: String(localized: "Translated"), tint: .blue)
            }
            sourceBadge
            if let storeRoot = skill.storeRoot {
                SkillMetaBadge(text: storeRoot.displayName)
                    .help(skill.canonicalPath?.path ?? "")
            }
            if [.skillsManager, .skillsCLI, .manual].contains(skill.provenance.provider) {
                SkillMetaBadge(text: skill.provenance.provider.displayName)
            }
        }
        .frame(maxWidth: 180, alignment: .trailing)
    }

    private var sourceBadge: some View {
        let label: String
        switch skill.source {
        case .local:                          label = String(localized: "Local")
        case .openClaw:                       label = "OpenClaw"
        case .symlinked:                      label = String(localized: "Symlinked")
        case .plugin(let pluginSource, _):    label = pluginSource
        case .projectLocal:                   label = String(localized: "Project")
        }
        return SkillMetaBadge(text: label)
    }

    private var actionRow: some View {
        FlowLayout(hSpacing: 8, vSpacing: 8) {
            translateButton
            openInEditorButton
            starButton

            if case .projectLocal = skill.source {
                promoteButton
            }

            if skill.canUpdate {
                updateButton
            }
            if let onImportToLibrary {
                Button(action: onImportToLibrary) {
                    Label("Import to Library", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Move this Skill into the Skills Manager library and leave a link at its current path")
            }
            installButton
            if let onAddToCollection {
                Button(action: onAddToCollection) {
                    Label("Add to Collection…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if let onRemove {
                Button(role: .destructive, action: onRemove) {
                    Label(skill.canMoveToTrash ? String(localized: "Move to Trash…") : "\(skill.removalTitle)…",
                          systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    /// Collections, agents and projects in one place: where this Skill is in use.
    @ViewBuilder
    private var usageRows: some View {
        let agents = Array(Set(skill.compatibleAgents + usage.agentNames)).sorted()
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                usageLabel("Collections", systemImage: "folder")
                if usage.collections.isEmpty {
                    Text("None").foregroundStyle(.tertiary)
                } else {
                    FlowLayout(hSpacing: 6, vSpacing: 6) {
                        ForEach(usage.collections, id: \.id) { collection in
                            Button(collection.name) { onOpenCollection(collection.id) }
                                .buttonStyle(.link)
                                .help("Open this Collection")
                        }
                    }
                }
            }
            GridRow {
                usageLabel("Agents", systemImage: "cpu")
                if agents.isEmpty {
                    Text("None").foregroundStyle(.tertiary)
                } else {
                    FlowLayout(hSpacing: 6, vSpacing: 6) {
                        ForEach(agents, id: \.self) { SkillMetaBadge(text: $0) }
                    }
                }
            }
            GridRow {
                usageLabel("Projects", systemImage: "folder.badge.gearshape")
                if usage.projectNames.isEmpty {
                    Text("None").foregroundStyle(.tertiary)
                } else {
                    Text(usage.projectNames.joined(separator: ", "))
                        .textSelection(.enabled)
                }
            }
        }
        .font(.callout)
    }

    private func usageLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.leading)
    }

    private var translateButton: some View {
        Button(action: onTranslate) {
            if isTranslatingDescription {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Translating")
                }
            } else {
                Label("Translate Missing", systemImage: "globe")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(isTranslatingDescription || skill.baseDescription.isEmpty)
        .help("Translate this description only when the bundled translation catalog does not cover it")
    }

    private var starButton: some View {
        Button {
            onToggleStar()
        } label: {
            Label(
                skill.isStarred ? String(localized: "Unstar") : String(localized: "Star"),
                systemImage: skill.isStarred ? "star.fill" : "star"
            )
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .foregroundStyle(skill.isStarred ? .yellow : .secondary)
    }

    private var promoteButton: some View {
        Button {
            onPromote()
        } label: {
            Label("Promote to Global", systemImage: "arrow.up.circle")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var installButton: some View {
        Button {
            showInstallToAgent = true
        } label: {
            Label("Install to Agent…", systemImage: "square.and.arrow.down.on.square")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var updateButton: some View {
        Button(action: onUpdate) {
            Label("Update", systemImage: "arrow.clockwise")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Update using \(skill.provenance.provider.displayName)")
    }

    // MARK: Markdown body

    private var markdownBody: some View {
        MarkdownView(renderedMarkdownContent)
            .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
#Preview {
    SkillDetailView(skill: Skill.mockSkills.first)
        .frame(width: 500, height: 600)
}

#Preview("Empty") {
    SkillDetailView(skill: nil)
        .frame(width: 500, height: 600)
}
#endif
