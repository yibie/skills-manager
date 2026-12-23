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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showInstallToAgent = false
    @State private var starBounceCount = 0

    private var renderedMarkdownContent: String {
        SkillParser.parse(content: skill.markdownContent)
            .body
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if !renderedMarkdownContent.isEmpty {
                    markdownBody
                }
            }
            .padding(20)
        }
        .paperCanvas()
        .sheet(isPresented: $showInstallToAgent) {
            InstallToAgentView(skill: skill, onInstall: onInstallToAgent)
        }
    }

    // MARK: Header（藏书票式头卡）

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            BookplateTopRule()
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 16) {
                    Text(skill.displayName)
                        .font(.title2)
                        .fontWeight(.semibold)
                        .textSelection(.enabled)

                    Spacer(minLength: 12)

                    metaRow
                }

                if !skill.description.isEmpty {
                    Text(skill.description)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Divider()
                    .opacity(0.6)

                usageRows

                actionRow
                    .padding(.top, 2)
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ConsoleTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: ConsoleTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ConsoleTheme.cardRadius, style: .continuous)
                .stroke(ConsoleTheme.cardBorder, lineWidth: 1)
        )
        .shadow(color: ConsoleTheme.cardShadow, radius: 6, x: 0, y: 2)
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
                SkillMetaBadge(text: String(localized: "Translated"), tint: ConsoleTheme.accent)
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
        .frame(maxWidth: 200, alignment: .trailing)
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
            if let onAddToCollection {
                Button(action: onAddToCollection) {
                    Label("Add to Collection…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(ConsoleTheme.accent)
                .controlSize(.small)
            } else if let onImportToLibrary {
                Button(action: onImportToLibrary) {
                    Label("Import to Library", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .tint(ConsoleTheme.accent)
                .controlSize(.small)
                .help("Move this Skill into the Skills Manager library and leave a link at its current path")
            }

            starButton
            TactileCopyButton(
                label: String(localized: "Copy ID"),
                valueToCopy: skill.persistenceID
            )
            openInEditorButton

            if isTranslatingDescription {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.small)
                    Text("Translating")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Menu {
                if onAddToCollection != nil, let onImportToLibrary {
                    Button(action: onImportToLibrary) {
                        Label("Import to Library", systemImage: "tray.and.arrow.down")
                    }
                }
                Button {
                    showInstallToAgent = true
                } label: {
                    Label("Install to Agent…", systemImage: "square.and.arrow.down.on.square")
                }
                if case .projectLocal = skill.source {
                    Button(action: onPromote) {
                        Label("Promote to Global", systemImage: "arrow.up.circle")
                    }
                }
                if skill.canUpdate {
                    Button(action: onUpdate) {
                        Label("Update", systemImage: "arrow.clockwise")
                    }
                }
                Button(action: onTranslate) {
                    Label("Translate Missing", systemImage: "globe")
                }
                .disabled(isTranslatingDescription || skill.baseDescription.isEmpty)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(skill.filePath.path, forType: .string)
                } label: {
                    Label("Copy Path", systemImage: "doc.on.clipboard")
                }

                if let onRemove {
                    Divider()
                    Button(role: .destructive, action: onRemove) {
                        Label(
                            skill.canMoveToTrash ? String(localized: "Move to Trash…") : "\(skill.removalTitle)…",
                            systemImage: "trash"
                        )
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 20)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("More actions")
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
                            Button {
                                onOpenCollection(collection.id)
                            } label: {
                                Text(collection.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ConsoleTheme.accent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ConsoleTheme.accentSoft, in: Capsule())
                                    .overlay(
                                        Capsule()
                                            .stroke(ConsoleTheme.accent.opacity(0.24), lineWidth: 0.75)
                                    )
                            }
                            .buttonStyle(.plain)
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

    private var starButton: some View {
        Button {
            if !reduceMotion {
                starBounceCount += 1
            }
            onToggleStar()
        } label: {
            Label {
                Text(skill.isStarred ? String(localized: "Unstar") : String(localized: "Star"))
            } icon: {
                Image(systemName: skill.isStarred ? "star.fill" : "star")
                    .symbolEffect(.bounce, value: starBounceCount)
            }
            .foregroundStyle(skill.isStarred ? ConsoleTheme.starGold : Color.secondary)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(skill.isStarred ? ConsoleTheme.starGold : nil)
    }

    // MARK: Markdown body

    private var markdownBody: some View {
        MarkdownView(renderedMarkdownContent)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paperCard()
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
