import AppKit
import SwiftUI

/// The Import panel (plan Task 10): the user picks Skills, reviews every move, back-link and
/// rewritten reference, then imports. Nothing is selected by default unless the caller asks.
struct ImportSkillsSheet: View {
    @Environment(\.dismiss) private var dismiss

    let service: LibraryImportService
    let skills: [Skill]
    let preselected: Set<String>
    /// Rescans, then runs the preview against the fresh Skills.
    let runImport: (LibraryImportPreview) async -> LibraryImportResult

    private enum Step {
        case select
        case review(LibraryImportPreview)
        case done(LibraryImportResult)
    }

    @State private var candidates: [LibraryImportCandidate] = []
    @State private var selected: Set<String> = []
    @State private var filter = ""
    @State private var step: Step = .select
    @State private var isImporting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                switch step {
                case .select: selectView
                case let .review(preview): reviewView(preview)
                case let .done(result): doneView(result)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(ConsoleTheme.statusWarn).font(.callout)
                }
                Divider()
                footer
            }
            .padding(20)
            .navigationTitle("Import Skills")
        }
        .frame(minWidth: 760, minHeight: 540)
        .onAppear {
            candidates = service.candidates(skills: skills)
            selected = preselected.filter { id in candidates.contains { $0.id == id && $0.state.isImportable } }
        }
    }

    // MARK: Select

    private var shown: [LibraryImportCandidate] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return candidates }
        return candidates.filter {
            $0.skill.name.localizedCaseInsensitiveContains(query) || $0.location.localizedCaseInsensitiveContains(query)
        }
    }

    private var selectView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Each Skill you choose moves into ~/.skills-manager/library/skills. A link stays at its current path, so every agent that reads it today keeps seeing it.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Filter", text: $filter).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                Button("Select All Ready") {
                    selected.formUnion(shown.filter { $0.state == .ready }.map(\.id))
                }
                Button("Choose Folder…", action: chooseFolder)
                Spacer()
                Text("\(selected.count) selected").foregroundStyle(.secondary)
            }
            List {
                ForEach(Dictionary(grouping: shown, by: \.location).sorted { $0.key < $1.key }, id: \.key) { location, rows in
                    Section(location) {
                        ForEach(rows) { row in candidateRow(row) }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func candidateRow(_ row: LibraryImportCandidate) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(
                get: { selected.contains(row.id) },
                set: { if $0 { selected.insert(row.id) } else { selected.remove(row.id) } }
            ))
            .labelsHidden()
            .disabled(!row.state.isImportable)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(row.skill.name).fontWeight(.medium)
                    Text(row.owner).font(.caption).foregroundStyle(.secondary)
                    stateBadge(row.state)
                }
                Text(row.realDirectory.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                switch row.state {
                case .ready: EmptyView()
                case let .warning(text), let .blocked(text):
                    Text(text).font(.caption).foregroundStyle(ConsoleTheme.statusWarn).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func stateBadge(_ state: LibraryImportCandidate.State) -> some View {
        let label: String
        switch state {
        case .ready: label = String(localized: "Ready")
        case .warning: label = String(localized: "Warning")
        case .blocked: label = String(localized: "Blocked")
        }
        return Text(label)
            .font(.caption2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.secondary.opacity(0.12), in: Capsule())
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let added = service.candidates(inFolder: folder).filter { new in !candidates.contains { $0.id == new.id } }
        candidates += added
        if added.isEmpty { errorMessage = String(localized: "No Skill folders with a SKILL.md were found in \(folder.path).") }
    }

    // MARK: Review

    private func reviewView(_ preview: LibraryImportPreview) -> some View {
        List {
            Section {
                Text("Agents that read a Skill's old folder keep loading it through the link, even when you turn a Collection off. Removing that link by hand hides it there, but also breaks any other link that still names the old path.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(preview.rows, id: \.candidate.id) { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.candidate.skill.name).font(.headline)
                    Text("Move \(row.candidate.realDirectory.path) to \(row.candidate.libraryDirectory.path)").font(.caption)
                    Text("Link \(row.candidate.realDirectory.path) to the library copy").font(.caption)
                    if !row.collectionNames.isEmpty {
                        Text("Update membership in: \(row.collectionNames.joined(separator: ", ")). Collections loaded natively are rebuilt.").font(.caption)
                    }
                    if row.rewritesSkillRecord { Text("Keep its star and notes").font(.caption) }
                    if row.projectLinkCount > 0 {
                        Text("\(row.projectLinkCount) project link record(s) follow the Skill; the links themselves are not touched.").font(.caption)
                    }
                    if case let .warning(text) = row.candidate.state {
                        Text(text).font(.caption).foregroundStyle(ConsoleTheme.statusWarn)
                    }
                }
                .textSelection(.enabled)
            }
        }
        .listStyle(.inset)
    }

    // MARK: Done

    private func doneView(_ result: LibraryImportResult) -> some View {
        List {
            if !result.imported.isEmpty {
                Section("Imported") { ForEach(result.imported, id: \.self) { Text($0) } }
            }
            if !result.skipped.isEmpty {
                Section("Skipped") { ForEach(result.skipped, id: \.0) { Text("\($0.0): \($0.1)") } }
            }
            if !result.failed.isEmpty {
                Section("Failed, moved back") { ForEach(result.failed, id: \.0) { Text("\($0.0): \($0.1)") } }
            }
        }
        .listStyle(.inset)
    }

    // MARK: Footer

    @ViewBuilder
    private var footer: some View {
        HStack {
            switch step {
            case .select:
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Import…") {
                    do {
                        step = .review(try service.preview(selected: selected, candidates: candidates, skills: skills))
                        errorMessage = nil
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty)
            case let .review(preview):
                Button("Back") { step = .select }
                Spacer()
                if isImporting { ProgressView().controlSize(.small) }
                Button("Import \(preview.rows.count) Skill(s)") {
                    isImporting = true
                    Task { @MainActor in
                        let result = await runImport(preview)
                        isImporting = false
                        step = .done(result)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isImporting || preview.rows.isEmpty)
            case .done:
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}
