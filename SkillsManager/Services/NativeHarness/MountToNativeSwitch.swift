import Foundation
import SwiftData

/// Moves one agent between Mount (links in its skills folder) and native loading (an entry
/// in its own config), for every Collection whose intent includes it (plan Task 9).
///
/// To native: enable each eligible Collection natively, ask the harness whether it loads it,
/// then remove the old links of the Collections that verified, unless the user keeps them.
/// To Mount: disable each native Collection, then re-create its links.
/// Collections with members outside the library stay on Mount and are listed.
@MainActor
struct MountToNativeSwitch {
    enum Direction: Equatable, Sendable {
        case toNative
        case toMount
    }

    /// Another agent that reads the same folder, so it loses removed links too.
    struct DirectoryReader: Equatable, Sendable {
        enum Evidence: Equatable, Sendable {
            /// Skills Manager mounts that agent into the same folder.
            case sameFolder
            /// Measured in this project (spec §4.4, §5).
            case measured(String)
            /// Claimed, not measured here. The preview says "may read".
            case unmeasured(String)
        }

        let agentID: String
        let displayName: String
        let evidence: Evidence
    }

    struct LinkRemoval: Equatable, Sendable {
        let collectionID: UUID
        let skillID: String
        let linkName: String
    }

    struct StayOnMount: Equatable, Sendable {
        let collectionID: UUID
        let collectionName: String
        let reasons: [String]
    }

    struct Plan: Identifiable, Equatable {
        let id = UUID()
        let harnessID: String
        let direction: Direction
        let keepLinks: Bool
        let agentSkillsDirectory: URL
        /// Per Collection, the native enable (to native) or disable (to Mount) as previewed.
        let changes: [NativeCollectionService.Preview]
        /// To Mount: the Collections whose links come back.
        let remounts: [UUID]
        let stayOnMount: [StayOnMount]
        /// Empty when the links are kept.
        let linkRemovals: [LinkRemoval]
        /// Links kept because another Mount Collection or a Project Binding still uses them.
        let protectedLinkNames: [String]
        let readers: [DirectoryReader]
        /// Project reader outcomes the link removal changes (GlobalMountReaderImpactPreview).
        let readerOutcomeChanges: [ProjectBindingReaderOutcomeChange]
        let warnings: [String]
        /// Nothing runs while any is present.
        let blockers: [String]
        /// Follow-up commands a later step of the batch adds, stated up front (for example
        /// `marketplace remove` after the last Claude Code disable).
        let batchFollowUps: [NativeFollowUpCommand]
        /// The Amp toggle to clear before links come back (to Mount, app-set only).
        let toggleEdit: NativeConfigEdit?

        var isBlocked: Bool { !blockers.isEmpty || changes.contains(where: \.isBlocked) }

        /// What execute must find again.
        var comparable: [String] {
            changes.map { "\($0.collectionID) \($0.action) \($0.change?.comparableEffect ?? [])" }
                + linkRemovals.map { "-link \($0.collectionID) \($0.linkName)" }
                + remounts.map { "+links \($0)" }
                + stayOnMount.map { "mount \($0.collectionID)" }
                + blockers
        }
    }

    struct Result: Equatable, Sendable {
        var switched: [UUID] = []
        var failed: [(UUID, String)] = []
        var removedLinks: [String] = []
        var keptLinks: [String] = []
        var warnings: [String] = []
        var modeChanged = false

        static func == (lhs: Result, rhs: Result) -> Bool {
            lhs.switched == rhs.switched && lhs.failed.map(\.0) == rhs.failed.map(\.0)
                && lhs.removedLinks == rhs.removedLinks && lhs.keptLinks == rhs.keptLinks
                && lhs.warnings == rhs.warnings && lhs.modeChanged == rhs.modeChanged
        }
    }

    enum SwitchError: Error, Equatable, LocalizedError {
        case blocked
        case previewStale

        var errorDescription: String? {
            switch self {
            case .blocked: String(localized: "This switch is blocked. Review the preview.")
            case .previewStale: String(localized: "Collections, links or the agent's config changed after the preview. Review a fresh preview.")
            }
        }
    }

    let service: NativeCollectionService
    let modelContext: ModelContext
    /// The agent's Mount folder. Injected so tests never touch a real one.
    let agentSkillsDirectory: URL
    let canonicalDirectory: URL
    /// Members a Project Binding still needs in the Mount folder.
    let projectProtectedSkillIDs: (CollectionRecord) throws -> Set<String>
    /// The same, for project reader outcomes shown in the preview.
    let readerOutcomeChanges: (CollectionRecord) throws -> [ProjectBindingReaderOutcomeChange]
    var importedPaths: [String: String] = [:]

    var harnessID: String { service.adapter.harnessID }

    static func live(harnessID: String, modelContext: ModelContext, skills: [Skill], compatibility: ProjectBindingCompatibility) -> MountToNativeSwitch? {
        guard let service = NativeCollectionService.live(harnessID: harnessID, modelContext: modelContext),
              let agent = AgentRegistry.agent(id: harnessID)
        else { return nil }
        func impact(_ collection: CollectionRecord) throws -> GlobalMountReaderImpactPreview {
            try ProjectBindingService.globalMountReaderImpactPreview(
                collectionID: collection.id,
                agentID: harnessID,
                desiredMounted: false,
                modelContext: modelContext,
                skills: skills,
                compatibility: compatibility
            )
        }
        return MountToNativeSwitch(
            service: service,
            modelContext: modelContext,
            agentSkillsDirectory: AgentRegistry.resolvedSkillsDir(for: agent),
            canonicalDirectory: AgentRegistry.canonicalGlobalSkillsDir,
            projectProtectedSkillIDs: { try impact($0).protectedProjectMemberSkillIDs },
            readerOutcomeChanges: { try impact($0).readerOutcomeChanges },
            importedPaths: AgentRegistry.storedImportedAgentFolders()
        )
    }

    // MARK: - Plan

    func plan(_ direction: Direction, keepLinks: Bool = false, skills: [Skill]) throws -> Plan {
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
            .sorted { ($0.sortOrder, $0.id.uuidString) < ($1.sortOrder, $1.id.uuidString) }
        let nativeEdges = NativeCollectionService.nativeEdges(modelContext: modelContext)
        func edge(_ collection: CollectionRecord) -> CollectionMountIntentEdge {
            CollectionMountIntentEdge(collectionID: collection.id, agentID: harnessID)
        }

        var changes: [NativeCollectionService.Preview] = []
        var stay: [StayOnMount] = []
        var remounts: [UUID] = []
        var removals: [LinkRemoval] = []
        var protectedNames: [String] = []
        var outcomeChanges: [ProjectBindingReaderOutcomeChange] = []
        var warnings: [String] = []
        var blockers: [String] = []
        var batchFollowUps: [NativeFollowUpCommand] = []
        var toggleEdit: NativeConfigEdit?

        switch direction {
        case .toNative:
            let intended = collections.filter {
                $0.mountedAgentIDs.contains(harnessID) && !nativeEdges.contains(edge($0))
            }
            var switching: [CollectionRecord] = []
            for collection in intended {
                let resolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: skills)
                let refusals = service.materializer.refusals(for: resolution.members)
                if !resolution.missingIDs.isEmpty || !refusals.isEmpty {
                    stay.append(StayOnMount(
                        collectionID: collection.id,
                        collectionName: collection.name,
                        reasons: resolution.missingIDs.map { "\($0): \(ActivationService.missingLibraryMemberReason)" }
                            + refusals.map { "\($0.linkName): \($0.reason)" }
                    ))
                    continue
                }
                changes.append(try service.preview(
                    .enable, collection: collection, members: resolution.members,
                    missingMemberIDs: [], allCollections: collections))
                switching.append(collection)
            }

            // Links of every Collection being switched protect nothing; neither do native ones.
            let switchedEdges = Set(switching.map(edge))
            let mountProtected = CollectionSupport.protectedMountedMemberIDs(
                atDestinationOf: harnessID,
                excluding: switchedEdges,
                collections: collections,
                skills: skills,
                importedPaths: importedPaths,
                nativeEdges: nativeEdges
            )
            for collection in switching {
                let members = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: skills).members
                let projectProtected = try projectProtectedSkillIDs(collection)
                outcomeChanges += try readerOutcomeChanges(collection)
                for member in members {
                    let name = SymlinkInstaller.sanitize(member.name)
                    guard isOwnedLink(name: name, member: member) else { continue }
                    if mountProtected.contains(member.persistenceID) || projectProtected.contains(member.persistenceID) {
                        protectedNames.append(name)
                    } else if !removals.contains(where: { $0.linkName == name }) {
                        removals.append(LinkRemoval(collectionID: collection.id, skillID: member.persistenceID, linkName: name))
                    }
                }
            }
            if keepLinks, !removals.isEmpty {
                warnings.append(keptLinksWarning(removals.map(\.linkName)))
            }
            warnings += sharedMemberWarnings(
                collections: collections.filter { switchedEdges.contains(edge($0)) || nativeEdges.contains(edge($0)) },
                skills: skills
            )

        case .toMount:
            let native = collections.filter { nativeEdges.contains(edge($0)) }
            for collection in native {
                let resolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: skills)
                changes.append(try service.preview(
                    .disable, collection: collection, members: resolution.members,
                    missingMemberIDs: resolution.missingIDs, allCollections: collections))
                remounts.append(collection.id)
            }
            let projectNative = NativeProjectDestination.boundScopes(harnessID: harnessID, modelContext: modelContext)
            if !projectNative.isEmpty {
                blockers.append(String(localized: "\(projectNative.count) project(s) load Collections into this agent through project config. Unbind them, or keep this agent native."))
            }
            if harnessID == ClaudeCodeNativeAdapter.harnessID, !native.isEmpty {
                let remaining = try service.ledger().filter { row in
                    row.harnessID == harnessID && !native.contains { $0.id == row.collectionID && row.scope == NativeConfigScope.global.storageName }
                }
                let removal = NativeFollowUpCommand(
                    arguments: ["plugin", "marketplace", "remove", ClaudeCodeNativeAdapter.marketplaceName],
                    summary: String(localized: "Unregister the \(ClaudeCodeNativeAdapter.marketplaceName) marketplace: no Collection uses it")
                )
                // With one Collection its own disable already lists the removal; say it once.
                let listed = changes.contains { $0.change?.followUps.contains { $0.arguments == removal.arguments } == true }
                if remaining.isEmpty, !listed {
                    batchFollowUps.append(removal)
                }
            }
            if let amp = service.adapter as? AmpNativeAdapter {
                switch ampAgentsToggle(amp) {
                case let .clear(edit): toggleEdit = edit
                case let .blocked(reason): blockers.append(reason)
                case .none: break
                }
            }
        }

        return Plan(
            harnessID: harnessID,
            direction: direction,
            keepLinks: keepLinks,
            agentSkillsDirectory: agentSkillsDirectory,
            changes: changes,
            remounts: remounts,
            stayOnMount: stay,
            linkRemovals: keepLinks ? [] : removals,
            protectedLinkNames: Array(Set(protectedNames)).sorted(),
            readers: direction == .toNative && !removals.isEmpty && !keepLinks ? Self.readers(of: harnessID, importedPaths: importedPaths) : [],
            readerOutcomeChanges: keepLinks ? [] : outcomeChanges,
            warnings: warnings,
            blockers: blockers,
            batchFollowUps: batchFollowUps,
            toggleEdit: toggleEdit
        )
    }

    /// A link Mount created for this member: it points at the member's canonical directory.
    private func isOwnedLink(name: String, member: Skill) -> Bool {
        let link = agentSkillsDirectory.appendingPathComponent(name)
        // An import back-link is not a Mount link, even though it points at the same folder.
        if LibraryBackLinks.isBackLink(link) { return false }
        guard let raw = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return false }
        let target = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : link.deletingLastPathComponent().appendingPathComponent(raw)
        let canonical = ActivationService.canonicalPath(for: member, canonicalDir: canonicalDirectory)
        return target.resolvingSymlinksInPath().standardizedFileURL.path
            == canonical.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func keptLinksWarning(_ names: [String]) -> String {
        switch harnessID {
        case ClaudeCodeNativeAdapter.harnessID:
            // Measured (2.1.332): Claude Code deduplicates by real path, and the bare link wins.
            String(localized: "The old links stay. Claude Code loads each of these once, under its bare name, not as <collection>:<name>, because the link and the Collection point at the same folder: \(names.joined(separator: ", ")).")
        case AmpNativeAdapter.harnessID:
            String(localized: "The old links stay, and Amp loads its native folder first, so it keeps using the linked copy of: \(names.joined(separator: ", ")).")
        default:
            String(localized: "The old links stay, so this agent may list these twice: \(names.joined(separator: ", ")).")
        }
    }

    /// Phase 0 1c: one Skill in several Collections enabled for Claude Code loads once, and its
    /// prefix depends on which Collections are enabled.
    private func sharedMemberWarnings(collections: [CollectionRecord], skills: [Skill]) -> [String] {
        guard harnessID == ClaudeCodeNativeAdapter.harnessID else { return [] }
        var owners: [String: [String]] = [:]
        for collection in collections {
            for member in CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: skills).members {
                owners[SymlinkInstaller.sanitize(member.name), default: []].append(collection.name)
            }
        }
        return owners.filter { $0.value.count > 1 }.sorted { $0.key < $1.key }.map { name, collections in
            String(localized: "\(name) is in \(collections.joined(separator: ", ")). Claude Code loads it once, and its prefix depends on which of these are enabled.")
        }
    }

    enum AmpToggleState {
        case none
        case clear(NativeConfigEdit)
        case blocked(String)
    }

    /// `disableGlobalAgentsSkills` hides Amp's Mount folder. Back on Mount it must be off.
    private func ampAgentsToggle(_ amp: AmpNativeAdapter) -> AmpToggleState {
        let records = (try? modelContext.fetch(FetchDescriptor<NativeHarnessSettingsRecord>())) ?? []
        let setByApp = records.first { $0.harnessID == harnessID }?.disableGlobalAgentsSkills == true
        switch amp.planToggle(key: AmpNativeAdapter.disableGlobalAgentsSkillsKey, enabled: false, setByApp: setByApp) {
        case .unchanged:
            return .none
        case let .edit(edit):
            return .clear(edit)
        case let .refused(refusal):
            return .blocked(String(localized: "Amp hides \(agentSkillsDirectory.path) (\(AmpNativeAdapter.disableGlobalAgentsSkillsKey) is on), so links there would not load. \(ProjectNativeConfigPlanner.describe(refusal))"))
        }
    }

    /// Agents that read the same folder. Cross-readers come from the spec, with their evidence.
    static func readers(of harnessID: String, importedPaths: [String: String]) -> [DirectoryReader] {
        guard let agent = AgentRegistry.agent(id: harnessID) else { return [] }
        let folder = AgentRegistry.resolvedSkillsDir(for: agent, importedPaths: importedPaths)
            .resolvingSymlinksInPath().standardizedFileURL.path
        var readers = AgentRegistry.all.filter { other in
            other.id != harnessID
                && AgentRegistry.resolvedSkillsDir(for: other, importedPaths: importedPaths)
                    .resolvingSymlinksInPath().standardizedFileURL.path == folder
        }.map { DirectoryReader(agentID: $0.id, displayName: $0.displayName, evidence: .sameFolder) }
        let cross: [String: [(String, DirectoryReader.Evidence)]] = [
            ClaudeCodeNativeAdapter.harnessID: [
                ("amp", .measured(String(localized: "Amp scans ~/.claude/skills."))),
                ("opencode", .unmeasured(String(localized: "Not verified."))),
                ("cursor", .unmeasured(String(localized: "Not verified."))),
            ],
        ]
        for (id, evidence) in cross[harnessID] ?? [] where !readers.contains(where: { $0.agentID == id }) {
            readers.append(DirectoryReader(agentID: id, displayName: AgentRegistry.agent(id: id)?.displayName ?? id, evidence: evidence))
        }
        return readers
    }

    // MARK: - Execute

    func execute(_ previewed: Plan, skills: [Skill]) async throws -> Result {
        guard !previewed.isBlocked else { throw SwitchError.blocked }
        let fresh = try plan(previewed.direction, keepLinks: previewed.keepLinks, skills: skills)
        guard fresh.comparable == previewed.comparable else { throw SwitchError.previewStale }

        var result = Result()
        var writtenFiles = Set<String>()
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        let edgesBefore = NativeCollectionService.nativeEdges(modelContext: modelContext)

        for change in previewed.changes {
            guard let collection = collections.first(where: { $0.id == change.collectionID }) else { continue }
            let resolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: skills)
            do {
                let now = try service.preview(
                    change.action, collection: collection, members: resolution.members,
                    missingMemberIDs: change.action == .enable ? resolution.missingIDs : [],
                    allCollections: collections)
                guard let nowChange = now.change, let previewedChange = change.change,
                      Self.sameEffect(now: nowChange, previewed: previewedChange, writtenFiles: writtenFiles,
                                      batchFollowUps: previewed.batchFollowUps)
                else {
                    result.failed.append((collection.id, SwitchError.previewStale.localizedDescription))
                    continue
                }
                let applied = try await service.apply(now, collection: collection, members: resolution.members)
                writtenFiles.formUnion(nowChange.edits.map(\.snapshot.url.path))
                result.warnings += applied.warnings
                switch applied.health {
                case .healthy, .notChecked:
                    break
                case .broken, .unverified:
                    // Not shown to load: keep the links so nothing disappears.
                    result.failed.append((collection.id, String(localized: "\(collection.name): kept its links, because \(AgentRegistry.agent(id: harnessID)?.displayName ?? harnessID) was not shown to load it.")))
                    result.keptLinks += previewed.linkRemovals.filter { $0.collectionID == collection.id }.map(\.linkName)
                    continue
                }
                result.switched.append(collection.id)
            } catch {
                result.failed.append((collection.id, error.localizedDescription))
            }
        }

        switch previewed.direction {
        case .toNative:
            let switched = Set(result.switched)
            // A Collection that failed or kept its links is still on Mount: its members keep
            // their links, even when the preview credited the removal to a switched Collection.
            let stillProtected = CollectionSupport.protectedMountedMemberIDs(
                atDestinationOf: harnessID,
                excluding: Set(switched.map { CollectionMountIntentEdge(collectionID: $0, agentID: harnessID) }),
                collections: collections,
                skills: skills,
                importedPaths: importedPaths,
                nativeEdges: edgesBefore
            )
            for removal in previewed.linkRemovals {
                let removable = collections.contains { collection in
                    switched.contains(collection.id)
                        && CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: skills)
                            .members.contains { $0.persistenceID == removal.skillID }
                }
                guard removable else { continue }
                guard let member = skills.first(where: { $0.persistenceID == removal.skillID }) else { continue }
                if stillProtected.contains(removal.skillID) {
                    result.keptLinks.append(removal.linkName)
                    continue
                }
                let report = ActivationService.unmount(skills: [member], agentSkillsDir: agentSkillsDirectory, canonicalDir: canonicalDirectory)
                if report.changed.isEmpty {
                    result.keptLinks.append(removal.linkName)
                } else {
                    result.removedLinks.append(removal.linkName)
                }
            }
            if result.failed.isEmpty {
                try setMode(.native)
                result.modeChanged = true
            }

        case .toMount:
            // Clear Amp's hiding toggle only once every disable succeeded; a partial switch back
            // stays native and keeps the user's setting.
            // The disables may have rewritten the same file, so plan the toggle again here.
            if previewed.toggleEdit != nil, result.failed.isEmpty, let amp = service.adapter as? AmpNativeAdapter {
                switch ampAgentsToggle(amp) {
                case .none:
                    break
                case let .clear(toggle):
                    do {
                        _ = try ConfigFileWriter(backupRoot: amp.backupRoot).write(toggle.newText, replacing: toggle.snapshot)
                        if let record = try settingsRecord() { record.disableGlobalAgentsSkills = nil }
                    } catch {
                        result.failed.append((UUID(), "\(AmpNativeAdapter.disableGlobalAgentsSkillsKey): \(error.localizedDescription)"))
                    }
                case let .blocked(reason):
                    result.failed.append((UUID(), reason))
                }
            }
            let switched = Set(result.switched)
            for collectionID in previewed.remounts where switched.contains(collectionID) {
                guard let collection = collections.first(where: { $0.id == collectionID }) else { continue }
                let resolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: skills)
                do {
                    let report = try ActivationService.mount(
                        skills: resolution.members, agentSkillsDir: agentSkillsDirectory, canonicalDir: canonicalDirectory)
                    result.warnings += report.skipped.map { "\($0.skillID): \($0.reason)" }
                } catch {
                    result.warnings.append(error.localizedDescription)
                }
                // The native disable removed the agent from the intent; Mount keeps it.
                if !collection.mountedAgentIDs.contains(harnessID) { collection.mountedAgentIDs.append(harnessID) }
            }
            if result.failed.isEmpty {
                try setMode(.mount)
                result.modeChanged = true
            }
            try modelContext.save()
        }
        return result
    }

    /// The previewed effect, or a drift only this batch caused: a file it already wrote, or a
    /// follow-up the preview stated for the batch.
    static func sameEffect(
        now: NativeConfigChange,
        previewed: NativeConfigChange,
        writtenFiles: Set<String>,
        batchFollowUps: [NativeFollowUpCommand]
    ) -> Bool {
        if now.comparableEffect == previewed.comparableEffect { return true }
        guard now.refusal == nil, now.action == previewed.action else { return false }
        let extraFollowUps = now.followUps.filter { !previewed.followUps.contains($0) }
        guard extraFollowUps.allSatisfy(batchFollowUps.contains),
              previewed.followUps.allSatisfy(now.followUps.contains)
        else { return false }
        let nowFiles = Set(now.edits.map(\.snapshot.url.path))
        let previewedFiles = Set(previewed.edits.map(\.snapshot.url.path))
        let editsMatch = now.edits.map(\.operation) == previewed.edits.map(\.operation)
            || (nowFiles.isSubset(of: previewedFiles) && nowFiles.isSubset(of: writtenFiles))
        return editsMatch
            && Set(now.ledgerDeletes) == Set(previewed.ledgerDeletes)
    }

    private func settingsRecord() throws -> NativeHarnessSettingsRecord? {
        try modelContext.fetch(FetchDescriptor<NativeHarnessSettingsRecord>()).first { $0.harnessID == harnessID }
    }

    private func setMode(_ mode: NativeHarnessMode) throws {
        let record = try settingsRecord() ?? {
            let created = NativeHarnessSettingsRecord(harnessID: harnessID)
            modelContext.insert(created)
            return created
        }()
        record.mode = mode.rawValue
        try modelContext.save()
    }
}
