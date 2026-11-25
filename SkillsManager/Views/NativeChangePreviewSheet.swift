import SwiftUI

/// Preview of a native enable or disable: every harness state change, before any is made.
struct NativeChangePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss

    let preview: NativeCollectionService.Preview
    let harnessName: String
    let skillName: (String) -> String
    let onConfirm: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(preview.action == .enable
                    ? "Claude Code will load \(preview.collectionName) from Skills Manager. No Skill is copied."
                    : "Claude Code will stop loading \(preview.collectionName). Skills stay in the library.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                List {
                    if !preview.missingMemberIDs.isEmpty || !preview.blockedMembers.isEmpty {
                        Section("Blocked") {
                            ForEach(preview.missingMemberIDs, id: \.self) { id in
                                Text("\(skillName(id)): no longer installed")
                            }
                            ForEach(Array(preview.blockedMembers.enumerated()), id: \.offset) { _, refusal in
                                Text("\(skillName(refusal.skillID)): \(reasonText(refusal.reason))")
                            }
                            Text("Import these Skills into the library, or remove them from the Collection, then try again.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let refusal = preview.change?.refusal {
                        Section("Blocked") {
                            Text(refusalText(refusal)).textSelection(.enabled)
                        }
                    }
                    if !preview.preparationSteps.isEmpty {
                        Section("First") {
                            ForEach(preview.preparationSteps, id: \.self) { Text($0).textSelection(.enabled) }
                        }
                    }
                    if let change = preview.change, change.refusal == nil {
                        Section("Changes") {
                            if change.isNoOp {
                                Text("\(harnessName) already matches. Only the Collection's intent is updated.")
                            }
                            ForEach(Array(change.edits.enumerated()), id: \.offset) { _, edit in
                                Text(editText(edit)).textSelection(.enabled)
                            }
                            if change.edits.isEmpty && !change.ledgerDeletes.isEmpty {
                                Text("The entry is already gone from the config; Skills Manager forgets it.")
                            }
                            ForEach(change.notes, id: \.self) { Text($0).textSelection(.enabled) }
                            ForEach(change.followUps, id: \.arguments) { command in
                                Text("\(command.summary): claude \(command.arguments.joined(separator: " "))")
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                .listStyle(.inset)

                Divider()
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }
                    Spacer()
                    Button(preview.action == .enable ? "Enable" : "Disable") {
                        onConfirm()
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(preview.isBlocked)
                }
            }
            .padding(20)
            .navigationTitle(preview.action == .enable ? "Enable in \(harnessName)" : "Disable in \(harnessName)")
        }
        .frame(minWidth: 620, minHeight: 360)
    }

    private func editText(_ edit: NativeConfigEdit) -> String {
        let file = edit.snapshot.url.path
        switch edit.operation {
        case let .setBool(path, value):
            return "Set \(path.joined(separator: ".")) = \(value) in \(file) (original backed up)"
        case let .removeKey(path):
            return "Remove \(path.joined(separator: ".")) from \(file) (original backed up)"
        case let .appendString(path, value):
            return "Add \"\(value)\" to \(path.joined(separator: ".")) in \(file) (original backed up)"
        case let .removeString(path, value):
            return "Remove \"\(value)\" from \(path.joined(separator: ".")) in \(file) (original backed up)"
        case let .setString(path, value):
            let previous = (try? edit.snapshot.text).flatMap { try? ConfigTextEditor.string(at: path, in: $0) }
            let from = previous.map { " from \"\($0)\"" } ?? ""
            return "Set \(path.joined(separator: "."))\(from) to \"\(value)\" in \(file) (original backed up)"
        }
    }

    private func reasonText(_ reason: MaterializeReport.Refusal.Reason) -> String {
        switch reason {
        case .outsideLibrary: "not in the Skills Manager library"
        case .nameCollision: "another member has the same name"
        case .occupiedByForeignEntry: "the Collection folder holds a file with this name"
        }
    }

    private func refusalText(_ refusal: NativePlanRefusal) -> String {
        switch refusal {
        case let .unownedEntry(file, keyPath):
            "\(keyPath.joined(separator: ".")) in \(file) was not written by Skills Manager. It is left as it is."
        case let .changedExternally(file, keyPath, expected):
            "\(keyPath.joined(separator: ".")) in \(file) no longer holds \(expected). It was changed outside Skills Manager and is left as it is."
        case let .configNotEditable(file, reason, manualEntry):
            "\(file.isEmpty ? "" : file + ": ")\(reason)\nAdd this by hand instead: \(manualEntry)"
        }
    }
}
