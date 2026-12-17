import SwiftUI

struct ProjectSkillsView: View {
    let projectURL: URL?
    let skills: [Skill]
    let isLoading: Bool
    @Binding var selectedSkill: Skill?
    let onPromote: (Skill) async -> Void
    var projectBindings: [ProjectBindingPresentation] = []
    var onOpenProject: () -> Void = {}
    var onOpenCollectionList: () -> Void = {}
    var onOpenCollection: (UUID) -> Void = { _ in }
    var onReapplyProjectBinding: (ProjectBindingPresentation) -> Void = { _ in }
    var onUnbindProject: (ProjectBindingPresentation) -> Void = { _ in }
    var onChangeProjectGitExclude: (ProjectBindingPresentation, Bool) -> Void = { _, _ in }
    var onChooseProjectAgain: (ProjectBindingPresentation) -> Void = { _ in }
    var onRetryProjectBinding: (ProjectBindingPresentation) -> Void = { _ in }
    var onOpenPrivacySecurity: () -> Void = {}

    @State private var searchText = ""

    private var searchedSkills: [Skill] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return skills }
        return skills.filter { skill in
            skill.name.localizedCaseInsensitiveContains(query)
                || skill.displayName.localizedCaseInsensitiveContains(query)
                || skill.description.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        Group {
            if projectURL == nil {
                emptyState
            } else {
                VStack(spacing: 0) {
                    ProjectBindingsSection(
                        context: .project,
                        bindings: projectBindings,
                        onOpenCollection: onOpenCollection,
                        onOpenCollectionList: onOpenCollectionList,
                        onReapply: onReapplyProjectBinding,
                        onUnbind: onUnbindProject,
                        onChangeGitExclude: onChangeProjectGitExclude,
                        onChooseProjectAgain: onChooseProjectAgain,
                        onTryAgain: onRetryProjectBinding,
                        onOpenPrivacySecurity: onOpenPrivacySecurity
                    )
                    .padding(12)

                    Divider()

                    Group {
                        if isLoading {
                            ProgressView("Scanning project...")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if skills.isEmpty {
                            ContentUnavailableView(
                                "No Project Skills Found",
                                systemImage: "tray",
                                description: Text("No SKILL.md or .mdc files were found. Project Bindings are listed above.")
                            )
                        } else if searchedSkills.isEmpty {
                            ContentUnavailableView(
                                "No Results",
                                systemImage: "magnifyingglass",
                                description: Text("No skills match \"\(searchText)\".")
                            )
                        } else {
                            List(searchedSkills, selection: $selectedSkill) { skill in
                                ProjectSkillRow(
                                    skill: skill,
                                    onPromote: { Task { await onPromote(skill) } }
                                )
                                .listRowSeparator(.hidden)
                                .tag(skill)
                            }
                            .listStyle(.plain)
                        }
                    }
                }
            }
        }
        .navigationTitle(projectURL.map { String(localized: "Project: \($0.lastPathComponent)") } ?? String(localized: "Project"))
        .frame(minWidth: 260)
        .searchable(text: $searchText, prompt: "Search project skills")
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Project Open", systemImage: "folder")
        } description: {
            Text("Open a Project to scan local Skills and review its Collection Bindings.")
        } actions: {
            Button("Open Project…", action: onOpenProject)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("project.open")
        }
    }
}

// MARK: - Row

private struct ProjectSkillRow: View {
    let skill: Skill
    let onPromote: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(skill.displayName)
                    .font(.body)
                    .fontWeight(.medium)
                Spacer()
                Text(skill.filePath.pathExtension == "mdc" ? ".mdc" : "SKILL.md")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.secondary.opacity(0.1), in: Capsule())
            }
            if !skill.description.isEmpty {
                Text(skill.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Button(action: onPromote) {
                Label("Promote to Global", systemImage: "arrow.up.circle")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

#Preview {
    @Previewable @State var selected: Skill? = nil
    ProjectSkillsView(
        projectURL: URL(fileURLWithPath: "/Users/user/my-project"),
        skills: [],
        isLoading: false,
        selectedSkill: $selected,
        onPromote: { _ in }
    )
    .frame(width: 300, height: 400)
}
