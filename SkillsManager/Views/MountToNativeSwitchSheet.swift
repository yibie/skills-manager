import SwiftUI

/// Preview of moving one agent between links and native loading. Lists every config change,
/// every link removed and every other reader of the folder before anything happens.
struct MountToNativeSwitchSheet: View {
    @Environment(\.dismiss) private var dismiss

    let plan: MountToNativeSwitch.Plan
    let collectionName: (UUID) -> String
    /// Re-plans with links kept or removed.
    let onKeepLinksChange: (Bool) -> Void
    let onConfirm: () -> Void

    private var agentName: String {
        AgentRegistry.agent(id: plan.harnessID)?.displayName ?? plan.harnessID
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(plan.direction == .toNative
                    ? String(localized: "\(agentName) will load these Collections from the Skills Manager library through its own config, instead of links in \(plan.agentSkillsDirectory.path).")
                    : String(localized: "\(agentName) will stop loading Collections through its config. Their links in \(plan.agentSkillsDirectory.path) come back."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if plan.direction == .toNative {
                    Toggle("Keep the old links", isOn: Binding(
                        get: { plan.keepLinks },
                        set: { onKeepLinksChange($0) }
                    ))
                    .help("Other agents that read the same folder keep their Skills, and this agent keeps loading the linked copy under its bare name.")
                }

                List {
                    if !plan.blockers.isEmpty {
                        Section("Blocked") {
                            ForEach(plan.blockers, id: \.self) { Text($0).textSelection(.enabled) }
                        }
                    }
                    Section(plan.direction == .toNative ? String(localized: "Enable natively") : String(localized: "Disable natively")) {
                        if plan.changes.isEmpty {
                            Text("No Collection to move.")
                        }
                        ForEach(plan.changes) { preview in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(preview.collectionName).font(.headline)
                                ForEach(preview.preparationSteps, id: \.self) { Text($0).font(.caption) }
                                if let refusal = preview.change?.refusal {
                                    Text(ProjectNativeConfigPlanner.describe(refusal))
                                        .font(.caption).foregroundStyle(ConsoleTheme.statusWarn)
                                }
                                ForEach(Array((preview.change?.edits ?? []).enumerated()), id: \.offset) { _, edit in
                                    Text(nativeEditText(edit)).font(.caption)
                                }
                                ForEach(preview.change?.followUps ?? [], id: \.arguments) { command in
                                    Text("Then: \(command.summary)").font(.caption)
                                }
                            }
                            .textSelection(.enabled)
                        }
                        ForEach(plan.batchFollowUps, id: \.arguments) { command in
                            Text("Last: \(command.summary)").font(.caption)
                        }
                        if plan.toggleEdit != nil {
                            Text("First: turn off \(AmpNativeAdapter.disableGlobalAgentsSkillsKey), which Skills Manager set, so Amp sees the links again.")
                                .font(.caption)
                        }
                    }
                    if !plan.stayOnMount.isEmpty {
                        Section("Stay on links") {
                            ForEach(plan.stayOnMount, id: \.collectionID) { stay in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(stay.collectionName)
                                    ForEach(stay.reasons, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                            Text("Import these members into the library, then switch again to move these Collections.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !plan.linkRemovals.isEmpty {
                        Section("Links removed from \(plan.agentSkillsDirectory.path)") {
                            Text(plan.linkRemovals.map(\.linkName).joined(separator: ", "))
                                .textSelection(.enabled)
                        }
                    }
                    if !plan.readers.isEmpty {
                        Section("Other agents that read this folder lose these Skills") {
                            ForEach(plan.readers, id: \.agentID) { reader in
                                Text(readerText(reader)).font(.callout)
                            }
                        }
                    }
                    if !plan.readerOutcomeChanges.isEmpty {
                        Section("Project readers") {
                            Text("\(plan.readerOutcomeChanges.count) project reader outcome(s) change. Review them in the project before confirming.")
                        }
                    }
                    Section {
                        Text("A link left by Import Skills at a Skill's old home is never removed here: other agents read it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !plan.protectedLinkNames.isEmpty {
                        Section("Links kept") {
                            Text("Another Collection on links or a Project Binding still uses: \(plan.protectedLinkNames.joined(separator: ", ")).")
                        }
                    }
                    if !plan.warnings.isEmpty {
                        Section("Note") {
                            ForEach(plan.warnings, id: \.self) { Text($0).textSelection(.enabled) }
                        }
                    }
                }
                .listStyle(.inset)

                Divider()
                HStack {
                    Button("Cancel", role: .cancel) { dismiss() }
                    Spacer()
                    Button(plan.direction == .toNative ? String(localized: "Switch to Native") : String(localized: "Switch to Links")) {
                        onConfirm()
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.isBlocked)
                }
            }
            .padding(20)
            .navigationTitle(plan.direction == .toNative
                ? String(localized: "\(agentName): Load Natively")
                : String(localized: "\(agentName): Load Through Links"))
        }
        .frame(minWidth: 680, minHeight: 480)
    }

    private func readerText(_ reader: MountToNativeSwitch.DirectoryReader) -> String {
        switch reader.evidence {
        case .sameFolder: String(localized: "\(reader.displayName): Skills Manager mounts it into the same folder.")
        case let .measured(note): String(localized: "\(reader.displayName) reads this folder. \(note)")
        case let .unmeasured(note): String(localized: "\(reader.displayName) may read this folder. \(note)")
        }
    }
}
