#!/bin/zsh
set -euo pipefail

readonly release_tag="v2.0.0"
readonly release_commit="79e1d278674608054637f225cdbb65cc017f5308"
readonly script_dir="${0:A:h}"
readonly repo_root="${script_dir:h}"
readonly fixture_dir="${repo_root}/Tests/Fixtures/Upgrade/v2.0.0"
readonly store_path="${fixture_dir}/SkillsManager.sqlite"
readonly manifest_path="${fixture_dir}/manifest.json"

actual_commit="$(git -C "${repo_root}" rev-parse "${release_tag}^{commit}")"
if [[ "${actual_commit}" != "${release_commit}" ]]; then
    print -u2 "${release_tag} resolves to ${actual_commit}; expected ${release_commit}"
    exit 1
fi

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/skills-manager-v2-fixture.XXXXXX")"
trap 'rm -rf -- "${tmp_dir:?}"' EXIT

released_skill_source="${tmp_dir}/Skill.swift"
skill_source="${tmp_dir}/SkillRecord.swift"
collection_source="${tmp_dir}/CollectionRecord.swift"
generator_source="${tmp_dir}/FixtureGenerator.swift"
generator_binary="${tmp_dir}/fixture-generator"
info_plist="${tmp_dir}/Info.plist"
generated_store="${tmp_dir}/SkillsManager.sqlite"
generated_manifest="${tmp_dir}/manifest.json"

# Compile the released declarations themselves. Current working-tree model types never enter
# the generator, so the fixture remains evidence about v2.0.0 rather than a simulation of it.
git -C "${repo_root}" show "${release_commit}:SkillsManager/Models/Skill.swift" \
    > "${released_skill_source}"
awk '/^extension SkillRecord/ { exit } { print }' "${released_skill_source}" > "${skill_source}"
git -C "${repo_root}" show "${release_commit}:SkillsManager/Models/Collection.swift" \
    > "${collection_source}"
git -C "${repo_root}" show "${release_commit}:SkillsManager/Info.plist" > "${info_plist}"

cat > "${generator_source}" <<'SWIFT'
import Foundation
import SwiftData

@main
struct FixtureGenerator {
    struct Manifest: Encodable {
        struct Release: Encodable {
            let tag: String
            let commitSHA: String
            let appVersion: String
            let build: String
        }

        struct GenerationEnvironment: Encodable {
            let macOSVersion: String
            let architecture: String
            let swiftVersion: String
            let xcodeVersion: String
        }

        struct SourceFile: Encodable {
            let path: String
            let sha256: String
        }

        struct Store: Encodable {
            let file: String
            let sha256: String
            let walCheckpointed: Bool
        }

        struct Expected: Encodable {
            struct Skill: Encodable {
                let skillID: String
                let isStarred: Bool
                let installState: String
                let installedAtUnixSeconds: Double?
                let notes: String?
            }

            struct Collection: Encodable {
                let id: UUID
                let name: String
                let sortOrder: Int
                let memberSkillIDs: [String]
                let mountedAgentIDs: [String]
                let projectPaths: [String]
            }

            let skills: [Skill]
            let collections: [Collection]
        }

        let schemaVersion: Int
        let release: Release
        let generationEnvironment: GenerationEnvironment
        let sourceFiles: [SourceFile]
        let store: Store
        let expected: Expected
    }

    private static let firstSkillID = "legacy:review"
    private static let secondSkillID = "legacy:format"
    private static let collectionID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private static let installedAt = 1_700_000_000.0

    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count >= 3 else {
            throw FixtureError.invalidArguments
        }

        switch CommandLine.arguments[1] {
        case "create-store":
            try createStore(at: URL(fileURLWithPath: CommandLine.arguments[2]))
        case "create-manifest":
            try createManifest(arguments: Array(CommandLine.arguments.dropFirst(2)))
        default:
            throw FixtureError.invalidArguments
        }
    }

    @MainActor
    private static func createStore(at storeURL: URL) throws {
        let schema = Schema([
            SkillRecord.self,
            CollectionRecord.self,
        ])
        let configuration = ModelConfiguration("SkillsManager", schema: schema, url: storeURL)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let review = SkillRecord(skillID: firstSkillID, isStarred: true, installState: "trial")
        review.installedAt = Date(timeIntervalSince1970: installedAt)
        review.notes = "Persisted by the released v2.0.0 schema"
        context.insert(review)

        let format = SkillRecord(skillID: secondSkillID, installState: "installed")
        context.insert(format)

        context.insert(CollectionRecord(
            id: collectionID,
            name: "Release 2.0 Fixture",
            sortOrder: 7,
            memberSkillIDs: [firstSkillID, secondSkillID],
            mountedAgentIDs: ["claude-code", "codex"],
            projectPaths: ["/Users/released-user/Projects/legacy-binding-placeholder"]
        ))
        try context.save()
    }

    private static func createManifest(arguments: [String]) throws {
        guard arguments.count == 12 else {
            throw FixtureError.invalidArguments
        }

        let manifest = Manifest(
            schemaVersion: 1,
            release: .init(
                tag: arguments[1],
                commitSHA: arguments[2],
                appVersion: arguments[3],
                build: arguments[4]
            ),
            generationEnvironment: .init(
                macOSVersion: arguments[7],
                architecture: arguments[8],
                swiftVersion: arguments[9],
                xcodeVersion: arguments[10]
            ),
            sourceFiles: [
                .init(path: "SkillsManager/Models/Skill.swift", sha256: arguments[5]),
                .init(path: "SkillsManager/Models/Collection.swift", sha256: arguments[6]),
            ],
            store: .init(file: "SkillsManager.sqlite", sha256: arguments[11], walCheckpointed: true),
            expected: .init(
                skills: [
                    .init(
                        skillID: firstSkillID,
                        isStarred: true,
                        installState: "trial",
                        installedAtUnixSeconds: installedAt,
                        notes: "Persisted by the released v2.0.0 schema"
                    ),
                    .init(
                        skillID: secondSkillID,
                        isStarred: false,
                        installState: "installed",
                        installedAtUnixSeconds: nil,
                        notes: nil
                    ),
                ],
                collections: [
                    .init(
                        id: collectionID,
                        name: "Release 2.0 Fixture",
                        sortOrder: 7,
                        memberSkillIDs: [firstSkillID, secondSkillID],
                        mountedAgentIDs: ["claude-code", "codex"],
                        projectPaths: ["/Users/released-user/Projects/legacy-binding-placeholder"]
                    ),
                ]
            )
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest)
        try data.write(to: URL(fileURLWithPath: arguments[0]), options: .atomic)
    }

    enum FixtureError: Error {
        case invalidArguments
    }
}
SWIFT

xcrun swiftc -parse-as-library \
    -module-cache-path "${tmp_dir}/module-cache" \
    "${skill_source}" \
    "${collection_source}" \
    "${generator_source}" \
    -o "${generator_binary}"
"${generator_binary}" create-store "${generated_store}"

checkpoint_result="$(sqlite3 "${generated_store}" 'PRAGMA wal_checkpoint(TRUNCATE); PRAGMA integrity_check;')"
if [[ "${checkpoint_result}" != *$'ok' ]]; then
    print -u2 "SQLite checkpoint/integrity check failed: ${checkpoint_result}"
    exit 1
fi
rm -f -- "${generated_store}-shm" "${generated_store}-wal"

app_version="$(plutil -extract CFBundleShortVersionString raw -o - "${info_plist}")"
build_version="$(plutil -extract CFBundleVersion raw -o - "${info_plist}")"
skill_source_sha="$(shasum -a 256 "${released_skill_source}" | awk '{ print $1 }')"
collection_source_sha="$(shasum -a 256 "${collection_source}" | awk '{ print $1 }')"
store_sha="$(shasum -a 256 "${generated_store}" | awk '{ print $1 }')"
macos_version="$(sw_vers -productVersion)"
architecture="$(uname -m)"
swift_version="$(xcrun swiftc --version 2>/dev/null | awk 'NR == 1 { print; exit }')"
xcode_version="$(xcodebuild -version | paste -sd ' ' -)"

"${generator_binary}" create-manifest \
    "${generated_manifest}" \
    "${release_tag}" \
    "${release_commit}" \
    "${app_version}" \
    "${build_version}" \
    "${skill_source_sha}" \
    "${collection_source_sha}" \
    "${macos_version}" \
    "${architecture}" \
    "${swift_version}" \
    "${xcode_version}" \
    "${store_sha}"

mkdir -p "${fixture_dir}"
cp "${generated_store}" "${store_path}"
cp "${generated_manifest}" "${manifest_path}"
rm -f -- "${store_path}-shm" "${store_path}-wal"

print "Created ${store_path}"
print "SHA-256 ${store_sha}"
