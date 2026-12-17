import SwiftUI

/// Preview of a native enable or disable: every harness state change, before any is made.
struct NativeChangePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss

    let preview: NativeCollectionService.Preview
    let harnessName: String
    let skillName: (String) -> String
    let onConfirm: () -> Void
    /// Opens the Import panel with the blocked members selected.
    var onImportMembers: (([String]) -> Void)? = nil

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(preview.action == .enable
                    ? String(localized: "\(harnessName) will load \(preview.collectionName) from Skills Manager. No Skill is copied.")
                    : String(localized: "\(harnessName) will stop loading \(preview.collectionName). Skills stay in the library."))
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
                            if let onImportMembers, !preview.blockedMembers.isEmpty {
                                Button("Import These Skills…") {
                                    let ids = preview.blockedMembers.map(\.skillID)
                                    dismiss()
                                    onImportMembers(ids)
                                }
                            }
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
                                Text(nativeEditText(edit)).textSelection(.enabled)
                            }
                            if change.edits.isEmpty && !change.ledgerDeletes.isEmpty {
                                Text("The entry is already gone from the config; Skills Manager forgets it.")
                            }
                            ForEach(change.notes, id: \.self) { Text($0).textSelection(.enabled) }
                            ForEach(change.followUps, id: \.arguments) { command in
                                Text("\(command.summary): \(command.arguments.joined(separator: " "))")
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
                    Button(preview.action == .enable ? String(localized: "Enable") : String(localized: "Disable")) {
                        onConfirm()
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(preview.isBlocked)
                }
            }
            .padding(20)
            .navigationTitle(preview.action == .enable ? String(localized: "Enable in \(harnessName)") : String(localized: "Disable in \(harnessName)"))
        }
        .frame(minWidth: 620, minHeight: 360)
    }

    private func reasonText(_ reason: MaterializeReport.Refusal.Reason) -> String {
        nativeRefusalReasonText(reason)
    }

    private func refusalText(_ refusal: NativePlanRefusal) -> String {
        ProjectNativeConfigPlanner.describe(refusal)
    }
}

func nativeRefusalReasonText(_ reason: MaterializeReport.Refusal.Reason) -> String {
    switch reason {
    case .outsideLibrary: String(localized: "not in the Skills Manager library")
    case .nameCollision: String(localized: "another member has the same name")
    case .occupiedByForeignEntry: String(localized: "the Collection folder holds a file with this name")
    }
}

/// One config edit, as every native preview shows it.
func nativeEditText(_ edit: NativeConfigEdit) -> String {
        let file = edit.snapshot.url.path
        switch edit.operation {
        case let .setBool(path, value):
            return String(localized: "Set \(path.joined(separator: ".")) = \(String(value)) in \(file) (original backed up)")
        case let .removeKey(path):
            return String(localized: "Remove \(path.joined(separator: ".")) from \(file) (original backed up)")
        case let .appendString(path, value):
            return String(localized: "Add \"\(value)\" to \(path.joined(separator: ".")) in \(file) (original backed up)")
        case let .removeString(path, value):
            return String(localized: "Remove \"\(value)\" from \(path.joined(separator: ".")) in \(file) (original backed up)")
        case let .setString(path, value):
            let previous = (try? edit.snapshot.text).flatMap { try? ConfigTextEditor.string(at: path, in: $0) }
            let key = path.joined(separator: ".")
            guard let previous else {
                return String(localized: "Set \(key) to \"\(value)\" in \(file) (original backed up)")
            }
            return String(localized: "Set \(key) from \"\(previous)\" to \"\(value)\" in \(file) (original backed up)")
        }
}
