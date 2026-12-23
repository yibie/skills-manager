import SwiftUI
import SwiftData

@main
struct SkillsManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        if !Self.usesUIStateMatrixFixture {
            AppSettings.migrateApiKeysToKeychainIfNeeded()
        }
    }

    var sharedModelContainer: ModelContainer = {
        let schema = SkillsManagerSchema.current
        let config = ModelConfiguration(
            "SkillsManager",
            schema: schema,
            isStoredInMemoryOnly: Self.usesUIStateMatrixFixture || Self.isHostingTests
        )
        do {
            let container = try ModelContainer(for: schema, configurations: [config])
            // Stores from before 3.0 have empty slugs. A failed backfill is retried next launch;
            // nothing reads a slug until a Collection is materialized.
            try? MainActor.assumeIsolated {
                try CollectionSlug.backfill(in: container.mainContext)
            }
            return container
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .tint(ConsoleTheme.accent)
        }
        .modelContainer(sharedModelContainer)
        .commands {
            SkillCommands()
        }

        Settings {
            SettingsView()
                .disabled(Self.usesUIStateMatrixFixture)
        }
    }

    /// The unit tests run inside this app. They must never open, migrate or backfill the
    /// user's real store. `xcodebuild test` sets XCTestConfigurationFilePath;
    /// scripts/run-tests.sh sets XCTestBundlePath.
    private static var isHostingTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
    }

    private static var usesUIStateMatrixFixture: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-state-matrix")
        #else
        false
        #endif
    }
}
