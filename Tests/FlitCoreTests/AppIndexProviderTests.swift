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

    @Test("Empty-query ordering places non-running user apps before system apps, running apps, and user files")
    func emptyQueryOrdersUnlaunchedAppsFirst() async throws {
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

        // Assign each item to its expected empty-query tier (0 = user non-running, 1 = system non-running, 2 = running, 3 = folder, 4 = file).
        func tier(of item: TargetItem) -> Int {
            switch item.payload {
            case .appURL(let url):
                if item.kindHint == "Running" { return 2 }
                return url.path.hasPrefix("/System/") ? 1 : 0
            case .folderURL:
                return 3
            case .fileURL:
                return 4
            default:
                return 5
            }
        }

        let tiers = targets.map(tier)
        #expect(tiers == tiers.sorted(), "Expected monotonic empty-query tier ordering, got non-monotonic tiers")

        // Confirm user non-running app appears at index 0 ahead of system apps, running apps, folder, and file.
        let userAppIndex = targets.firstIndex(where: { $0.title == "ZetaCustomApp" })
        let folderIndex = targets.firstIndex(where: { $0.title == "SampleFolder" })
        let fileIndex = targets.firstIndex(where: { $0.title == "notes.txt" })
        #expect(userAppIndex == 0)
        #expect(folderIndex != nil)
        #expect(fileIndex != nil)
        if let folderIndex, let fileIndex {
            #expect(folderIndex < fileIndex)
        }
        if let firstRunning = targets.firstIndex(where: { $0.kindHint == "Running" }), let folderIndex {
            #expect(firstRunning < folderIndex)
        }
    }
}
