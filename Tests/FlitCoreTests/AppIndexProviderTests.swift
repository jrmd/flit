import Foundation
import Testing
@testable import FlitCore

private func makeDummyAppBundle(name: String, in directory: URL) throws -> URL {
    let appURL = directory.appendingPathComponent("\(name).app", isDirectory: true)
    let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
    <key>CFBundleName</key><string>\(name)</string>
    <key>CFBundleIdentifier</key><string>com.flit.test.\(name.lowercased().replacingOccurrences(of: " ", with: "-"))</string>
    </dict></plist>
    """
    try plist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
    return appURL
}

@Suite("AppIndexProvider", .serialized)
struct AppIndexProviderTests {
    @Test("Indexes 320 dummy apps and queries stay sub-millisecond")
    func subMillisecondSearchOver320Apps() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-appindex-perf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        for i in 0..<320 {
            let prefix = switch i % 4 {
            case 0: "StudioApp"
            case 1: "FinderTool"
            case 2: "NotePad"
            default: "BrowserKit"
            }
            let appURL = tempDir.appendingPathComponent("\(prefix)\(i).app", isDirectory: true)
            try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        }

        let provider = AppIndexProvider(
            appDirectories: [tempDir],
            userDirectories: [],
            includeRunningApps: false,
            autoRefreshOnInit: false,
            enableLiveWatching: false
        )
        await provider.refreshIndex()

        let indexed = await provider.indexedApps()
        #expect(indexed.count == 320)

        let openAction = provider.actions()[0]
        let queries = ["stu", "find", "note1", "brow2", "tool", "pad", "kit", "studioapp99"]

        let clock = ContinuousClock()
        let start = clock.now
        var totalHits = 0
        for q in queries {
            let results = await provider.targets(for: openAction, query: q)
            totalHits += results.count
        }
        let elapsed = start.duration(to: clock.now)
        let totalMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        let avgMs = totalMs / Double(queries.count)

        #expect(totalHits > 0)
        #if DEBUG
        let thresholdMs = 5.0
        #else
        let thresholdMs = 1.0
        #endif
        #expect(avgMs < thresholdMs, "AppIndexProvider avg query across 320 apps took \(avgMs)ms (limit: \(thresholdMs)ms)")
    }

    @Test("Live FSEvents watcher detects newly created NewApp.app within 2s")
    func liveNewAppDetection() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-appindex-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        _ = try makeDummyAppBundle(name: "ExistingApp", in: tempDir)

        let provider = AppIndexProvider(
            appDirectories: [tempDir],
            userDirectories: [],
            watchedDirectories: [tempDir],
            includeRunningApps: false,
            autoRefreshOnInit: false,
            enableLiveWatching: true
        )
        defer { provider.stopWatching() }

        await provider.refreshIndex()
        let initial = await provider.indexedApps()
        #expect(initial.map(\.name).contains("ExistingApp"))
        #expect(!initial.map(\.name).contains("NewApp"))

        // Brief settle so FSEvents stream is fully attached before file creation.
        try await Task.sleep(for: .milliseconds(150))

        _ = try makeDummyAppBundle(name: "NewApp", in: tempDir)

        let openAction = provider.actions()[0]
        var found = false
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            let matches = await provider.targets(for: openAction, query: "NewApp")
            if matches.contains(where: { $0.title == "NewApp" }) {
                found = true
                break
            }
            try await Task.sleep(for: .milliseconds(75))
        }

        #expect(found == true, "Expected FSEvents watcher to detect NewApp.app within 2s")
    }

    @Test("Omnibox direct app matching returns standalone app launch actions in <1ms and ranks Open #1 for 'open'")
    func omniboxDirectAppMatching() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-appindex-omnibox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let antigravityURL = try makeDummyAppBundle(name: "Antigravity", in: tempDir)
        _ = try makeDummyAppBundle(name: "Figma", in: tempDir)
        _ = try makeDummyAppBundle(name: "OpenEditor", in: tempDir)

        actor LaunchedBox {
            var urls: [URL] = []
            func add(_ url: URL) { urls.append(url) }
            func all() -> [URL] { urls }
        }
        let launched = LaunchedBox()

        let provider = AppIndexProvider(
            appDirectories: [tempDir],
            userDirectories: [],
            includeRunningApps: false,
            autoRefreshOnInit: false,
            enableLiveWatching: false,
            openHandler: { await launched.add($0) }
        )
        await provider.refreshIndex()

        let registry = ActionRegistry(providers: [provider])

        // Strong direct app query surfaces standalone Antigravity action.
        let directMatches = registry.matchActions(query: "antigravity")
        let topDirect = directMatches.first
        #expect(topDirect?.action.title == "Antigravity")
        #expect(topDirect?.action.requiresTarget == false)
        #expect(topDirect?.action.directPayload == .appURL(antigravityURL))

        // Executing standalone direct action launches the app URL with target == nil.
        let feedback = try await registry.execute(action: topDirect!.action, target: nil)
        #expect(feedback.kind == .success)
        #expect(await launched.all() == [antigravityURL])

        // Prefix query "open" keeps registered "Open" action #1 ahead of "OpenEditor".
        let openMatches = registry.matchActions(query: "open")
        #expect(openMatches.first?.action.id == "open")

        // Latency sanity check on directActions.
        let clock = ContinuousClock()
        let start = clock.now
        var hits = 0
        for _ in 0..<20 {
            for q in ["anti", "fig", "open", "zznone"] {
                hits += provider.directActions(for: q, limit: 4).count
            }
        }
        let elapsed = start.duration(to: clock.now)
        let totalMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        let avgMs = totalMs / 80.0
        #expect(hits > 0)
        #if DEBUG
        let thresholdMs = 5.0
        #else
        let thresholdMs = 1.0
        #endif
        #expect(avgMs < thresholdMs, "directActions avg took \(avgMs)ms (limit: \(thresholdMs)ms)")
    }

    @Test("Empty-query ordering places user apps (running & non-running) before system apps, folders, and files")
    func emptyQueryOrdersUserAppsFirst() async throws {
        let userAppsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-order-apps-\(UUID().uuidString)", isDirectory: true)
        let userFilesDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-order-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: userAppsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userFilesDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: userAppsDir)
            try? FileManager.default.removeItem(at: userFilesDir)
        }

        _ = try makeDummyAppBundle(name: "ZetaCustomApp", in: userAppsDir)
        let folderURL = userFilesDir.appendingPathComponent("SampleFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let fileURL = userFilesDir.appendingPathComponent("notes.txt")
        try "hello".write(to: fileURL, atomically: true, encoding: .utf8)

        let systemAppsDir = URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        let provider = AppIndexProvider(
            appDirectories: [userAppsDir, systemAppsDir],
            userDirectories: [userFilesDir],
            includeRunningApps: true,
            autoRefreshOnInit: false,
            enableLiveWatching: false
        )
        await provider.refreshIndex()

        let openAction = provider.actions()[0]
        let targets = await provider.targets(for: openAction, query: "")
        #expect(!targets.isEmpty)

        // Expected tiers: 0 = user apps (non-`/System/`, running or not), 1 = system apps (`/System/`), 2 = folders, 3 = files.
        func tier(of item: TargetItem) -> Int {
            switch item.payload {
            case .appURL(let url):
                return url.path.hasPrefix("/System/") ? 1 : 0
            case .folderURL:
                return 2
            case .fileURL:
                return 3
            default:
                return 4
            }
        }

        let tiers = targets.map(tier)
        #expect(tiers == tiers.sorted(), "Expected monotonic empty-query tier ordering (user apps -> system apps -> folders -> files)")

        let userAppIndex = targets.firstIndex(where: { $0.title == "ZetaCustomApp" })
        let firstSystemIndex = targets.firstIndex(where: {
            if case .appURL(let url) = $0.payload { return url.path.hasPrefix("/System/") }
            return false
        })
        let folderIndex = targets.firstIndex(where: { $0.title == "SampleFolder" })
        let fileIndex = targets.firstIndex(where: { $0.title == "notes.txt" })

        #expect(userAppIndex != nil)
        #expect(folderIndex != nil)
        #expect(fileIndex != nil)
        if let userAppIndex, let firstSystemIndex {
            #expect(userAppIndex < firstSystemIndex)
        }
        if let firstSystemIndex, let folderIndex {
            #expect(firstSystemIndex < folderIndex)
        }
        if let folderIndex, let fileIndex {
            #expect(folderIndex < fileIndex)
        }

        // Running user apps (if any on the host) sit right alongside unlaunched user apps in tier 0, never buried below system apps.
        let runningUserApps = targets.filter {
            if case .appURL(let url) = $0.payload {
                return !url.path.hasPrefix("/System/") && $0.kindHint == "Running"
            }
            return false
        }
        if let firstSystemIndex {
            for running in runningUserApps {
                if let idx = targets.firstIndex(where: { $0.id == running.id }) {
                    #expect(idx < firstSystemIndex)
                }
            }
        }
    }

    @Test("System Settings ranks #1 across prefixes/typos/omnibox, helpers are ignored, and sync target filtering updates immediately")
    @MainActor
    func systemSettingsRankingAndSyncTargets() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-sysset-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        _ = try makeDummyAppBundle(name: "System Settings", in: tempDir)
        _ = try makeDummyAppBundle(name: "Antigravity Helper", in: tempDir)
        _ = try makeDummyAppBundle(name: "Helium Helper", in: tempDir)
        _ = try makeDummyAppBundle(name: "Safari", in: tempDir)

        // Start with autoRefreshOnInit: true to verify concurrent refreshIndex() awaits the active scan cleanly.
        let appIndex = AppIndexProvider(
            appDirectories: [tempDir],
            userDirectories: [],
            includeRunningApps: false,
            autoRefreshOnInit: true,
            enableLiveWatching: false
        )
        await appIndex.refreshIndex()

        let indexedNames = await appIndex.indexedApps().map(\.name)
        #expect(indexedNames.contains("System Settings"))
        #expect(!indexedNames.contains("Antigravity Helper"))
        #expect(!indexedNames.contains("Helium Helper"))

        let emojiCatalog = EmojiCatalog(recentsFileURL: nil, autoSave: false)
        let caffeinate = CaffeinateService()
        let systemCommands = SystemCommandProvider()
        let registry = ActionRegistry(providers: [appIndex, emojiCatalog, caffeinate, systemCommands])

        let openAction = appIndex.actions()[0]
        let systemQueries = ["sy", "sys", "syst", "system", "system s", "system settings", "sys set", "system setings"]

        for q in systemQueries {
            let openTargets = appIndex.targetsSync(for: openAction, query: q)
            #expect(openTargets != nil, "Expected sync targets for '\(q)'")
            #expect(openTargets?.first?.title == "System Settings", "Expected System Settings #1 in Open for '\(q)', got \(openTargets?.first?.title ?? "nil")")

            let omni = registry.matchActions(query: q)
            #expect(omni.first?.action.title == "System Settings", "Expected System Settings #1 in omnibox for '\(q)', got \(omni.first?.action.title ?? "nil")")
        }

        // "open system settings" omnibox phrase resolves System Settings #1.
        let openPhrase = registry.matchActions(query: "open system settings")
        #expect(openPhrase.first?.action.title == "System Settings")

        // "s" / "sy" must NOT let Emoji (alias "symbol") beat System Settings or Sleep.
        for q in ["s", "sy"] {
            let omni = registry.matchActions(query: q)
            if let emojiIdx = omni.firstIndex(where: { $0.action.id == "emoji" }),
               let sysIdx = omni.firstIndex(where: { $0.action.title == "System Settings" }) {
                #expect(sysIdx < emojiIdx, "Emoji beat System Settings on '\(q)'")
            }
        }

        // "system s" must NOT match Caffeinate (whose subtitle contains "Prevent system sleep").
        let systemS = registry.matchActions(query: "system s")
        #expect(!systemS.contains(where: { $0.action.id == "caffeinate" }))

        // LauncherViewModel updates targetMatches synchronously on targetQuery change via targetsSync (zero sleep).
        let frecencyDir = tempDir.appendingPathComponent("frecency", isDirectory: true)
        let frecency = FrecencyStore(fileURL: frecencyDir.appendingPathComponent("frecency.json"), autoSave: false)
        let vm = LauncherViewModel(registry: registry, frecency: frecency)
        vm.lockAction(openAction)
        vm.targetQuery = "sys set"
        #expect(vm.targetMatches.first?.title == "System Settings")
        vm.targetQuery = "saf"
        #expect(vm.targetMatches.first?.title == "Safari")
    }

    @Test("AppSearchScope.openOnly hides apps from stage-1 search while keeping them in Open")
    func appSearchScopeOpenOnly() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-scope-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        _ = try makeDummyAppBundle(name: "Safari", in: tempDir)
        _ = try makeDummyAppBundle(name: "Figma", in: tempDir)

        let appIndex = AppIndexProvider(
            appDirectories: [tempDir],
            userDirectories: [],
            includeRunningApps: false,
            autoRefreshOnInit: false,
            enableLiveWatching: false,
            appSearchScope: .openOnly
        )
        await appIndex.refreshIndex()

        let registry = ActionRegistry(providers: [appIndex])
        let openAction = appIndex.actions()[0]

        // L1 search hides apps when set to .openOnly.
        #expect(appIndex.directActions(for: "safari", limit: 10).isEmpty)
        let l1OpenOnly = registry.matchActions(query: "safari")
        #expect(!l1OpenOnly.contains(where: { $0.action.id.hasPrefix("direct-app:") }))

        // Open action and appTargets still list them.
        let openTargets = appIndex.targetsSync(for: openAction, query: "safari")
        #expect(openTargets?.first?.title == "Safari")
        let appsOnly = await appIndex.appTargets(query: "fig")
        #expect(appsOnly.first?.title == "Figma")

        // Switching back to .firstSearchAndOpen immediately restores L1 direct app matches.
        appIndex.appSearchScope = .firstSearchAndOpen
        let restored = registry.matchActions(query: "safari")
        #expect(restored.first?.action.title == "Safari")
        #expect(restored.first?.action.id.hasPrefix("direct-app:") == true)
    }

    @Test("Plugin hidden-app rules suppress exact matches from stage-1 search without affecting Open or unrelated apps")
    func pluginHiddenAppsSuppressStageOneOnly() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-hidden-apps-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        _ = try makeDummyAppBundle(name: "System Settings", in: tempDir)
        _ = try makeDummyAppBundle(name: "System Information", in: tempDir)
        _ = try makeDummyAppBundle(name: "Safari", in: tempDir)

        let appIndex = AppIndexProvider(
            appDirectories: [tempDir],
            userDirectories: [],
            includeRunningApps: false,
            autoRefreshOnInit: false,
            enableLiveWatching: false
        )
        await appIndex.refreshIndex()

        let registry = ActionRegistry(providers: [appIndex])
        let openAction = appIndex.actions()[0]

        // Hide by display name.
        appIndex.setPluginHiddenApps(["System Settings"])
        let byName = registry.matchActions(query: "system")
        #expect(!byName.contains(where: { $0.action.title == "System Settings" }))
        #expect(byName.contains(where: { $0.action.title == "System Information" }))
        #expect(registry.matchActions(query: "safari").first?.action.title == "Safari")
        #expect(appIndex.targetsSync(for: openAction, query: "settings")?.first?.title == "System Settings")

        // Hide by bundle ID.
        appIndex.setPluginHiddenApps(["com.flit.test.system-settings"])
        let byBundleID = appIndex.directActions(for: "settings", limit: 10)
        #expect(!byBundleID.contains(where: { $0.action.title == "System Settings" }))
        #expect(appIndex.targetsSync(for: openAction, query: "settings")?.first?.title == "System Settings")

        // Clearing hidden apps restores L1 match immediately.
        appIndex.setPluginHiddenApps([])
        #expect(appIndex.directActions(for: "settings", limit: 10).first?.action.title == "System Settings")
    }
}
