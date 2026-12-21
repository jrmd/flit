import Foundation
import os
import Testing
@testable import FlitCore

// MARK: - Redirect Stub URLProtocol

private final class StubRedirectURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (statusCode: Int, headers: [String: String], body: Data)

    private static let handlerLock = OSAllocatedUnfairLock<Handler?>(initialState: nil)
    private static let requestsLock = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

    static func install(_ handler: @escaping Handler) {
        requestsLock.withLock { $0 = [] }
        handlerLock.withLock { $0 = handler }
    }

    static func reset() {
        handlerLock.withLock { $0 = nil }
        requestsLock.withLock { $0 = [] }
    }

    static var recordedRequests: [URLRequest] {
        requestsLock.withLock { $0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestsLock.withLock { $0.append(request) }
        guard let handler = Self.handlerLock.withLock({ $0 }),
              let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let result = handler(request)
        if let response = HTTPURLResponse(
            url: url,
            statusCode: result.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: result.headers
        ) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: result.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

// MARK: - Test Utilities

private func makeTempDirectory(prefix: String = "flit-plugin-tests") throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeTestManifest(
    id: String = "test-plugin",
    name: String = "Test Plugin",
    version: String = "1.0.0",
    entry: String? = nil,
    permissions: [String] = ["url:open"],
    settings: [PluginSettingSchema] = [],
    actions: [PluginActionManifest] = []
) -> PluginManifest {
    PluginManifest(
        id: id,
        name: name,
        version: version,
        description: "A test plugin",
        author: "Flit Tests",
        category: "Productivity",
        icon: "sf:puzzlepiece.extension",
        entry: entry,
        permissions: permissions,
        settings: settings,
        actions: actions
    )
}

private func makeTestRecord(
    manifest: PluginManifest,
    directoryURL: URL,
    source: PluginInstallSource = .local,
    isEnabled: Bool = true,
    localExecApproved: Bool = false,
    approvedPermissions: [String]? = nil,
    pendingUpdate: PluginPendingUpdate? = nil
) -> InstalledPluginRecord {
    InstalledPluginRecord(
        id: manifest.id,
        manifest: manifest,
        directoryURL: directoryURL,
        source: source,
        isEnabled: isEnabled,
        localExecApproved: localExecApproved,
        approvedPermissions: approvedPermissions ?? manifest.permissions,
        pendingUpdate: pendingUpdate
    )
}

private final class RecordingHostBridge: PluginHostBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var _openedURLs: [URL] = []
    private var _openedFiles: [String] = []
    private var _revealedPaths: [String] = []
    private var _copiedTexts: [String] = []
    private var _pastedTexts: [String] = []
    private var _fetchedURLs: [URL] = []
    private var _execCalls: [(executable: String, arguments: [String], cwd: String?)] = []
    private var _logs: [(level: String, message: String)] = []
    private var _clipboard: String = ""
    private var _fetchHandler: (@Sendable (URL, String, [String: String], String?) async throws -> (Int, [String: String], String))?
    private var _execHandler: (@Sendable (String, [String], String?) async throws -> (Int32, String, String))?

    var openedURLs: [URL] { lock.withLock { _openedURLs } }
    var openedFiles: [String] { lock.withLock { _openedFiles } }
    var revealedPaths: [String] { lock.withLock { _revealedPaths } }
    var copiedTexts: [String] { lock.withLock { _copiedTexts } }
    var pastedTexts: [String] { lock.withLock { _pastedTexts } }
    var fetchedURLs: [URL] { lock.withLock { _fetchedURLs } }
    var execCalls: [(executable: String, arguments: [String], cwd: String?)] { lock.withLock { _execCalls } }
    var logs: [(level: String, message: String)] { lock.withLock { _logs } }

    func setFetchHandler(
        _ handler: @escaping @Sendable (URL, String, [String: String], String?) async throws -> (Int, [String: String], String)
    ) {
        lock.withLock { _fetchHandler = handler }
    }

    func setExecHandler(
        _ handler: @escaping @Sendable (String, [String], String?) async throws -> (Int32, String, String)
    ) {
        lock.withLock { _execHandler = handler }
    }

    func openURL(_ url: URL) async throws {
        lock.withLock { _openedURLs.append(url) }
    }

    func openFile(_ path: String) async throws {
        lock.withLock { _openedFiles.append(path) }
    }

    func revealInFinder(_ path: String) async throws {
        lock.withLock { _revealedPaths.append(path) }
    }

    func readClipboard() async throws -> String {
        lock.withLock { _clipboard }
    }

    func writeClipboard(_ text: String) async throws {
        lock.withLock {
            _clipboard = text
            _copiedTexts.append(text)
        }
    }

    func pasteText(_ text: String) async throws {
        lock.withLock { _pastedTexts.append(text) }
    }

    func fetch(
        url: URL,
        method: String,
        headers: [String: String],
        body: String?
    ) async throws -> (status: Int, headers: [String: String], body: String) {
        let handler = lock.withLock { () -> (@Sendable (URL, String, [String: String], String?) async throws -> (Int, [String: String], String))? in
            _fetchedURLs.append(url)
            return _fetchHandler
        }
        if let handler {
            return try await handler(url, method, headers, body)
        }
        return (200, ["content-type": "application/json"], #"{"ok":true}"#)
    }

    func execLocal(
        executable: String,
        arguments: [String],
        cwd: String?
    ) async throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let handler = lock.withLock { () -> (@Sendable (String, [String], String?) async throws -> (Int32, String, String))? in
            _execCalls.append((executable, arguments, cwd))
            return _execHandler
        }
        if let handler {
            return try await handler(executable, arguments, cwd)
        }
        return (0, "ok", "")
    }

    func log(level: String, message: String) async {
        lock.withLock { _logs.append((level, message)) }
    }
}

private final class MockRegistryFetcher: PluginRegistryFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var _responses: [URL: Data] = [:]

    func setResponse(_ data: Data, for url: URL) {
        lock.withLock { _responses[url] = data }
    }

    func fetchData(from url: URL) async throws -> Data {
        let data = lock.withLock { _responses[url] }
        guard let data else {
            throw PluginRegistryError.downloadFailed("No mock response for \(url.absoluteString)")
        }
        return data
    }
}

private final class MockShortcutsRunner: AppleShortcutsRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _shortcuts: [String]
    private var _runResult: String
    private var _shouldFailList = false
    private var _lastRun: (name: String, input: String?)?

    init(shortcuts: [String] = [], runResult: String = "Done!") {
        self._shortcuts = shortcuts
        self._runResult = runResult
    }

    var lastRun: (name: String, input: String?)? { lock.withLock { _lastRun } }

    func setShortcuts(_ shortcuts: [String]) {
        lock.withLock { _shortcuts = shortcuts }
    }

    func setRunResult(_ result: String) {
        lock.withLock { _runResult = result }
    }

    func setShouldFailList(_ fail: Bool) {
        lock.withLock { _shouldFailList = fail }
    }

    func listShortcuts() async throws -> [String] {
        let (fail, list) = lock.withLock { (_shouldFailList, _shortcuts) }
        if fail {
            throw FlitActionError.executionFailed("shortcuts list failed")
        }
        return list
    }

    func runShortcut(name: String, input: String?) async throws -> String {
        lock.withLock {
            _lastRun = (name, input)
            return _runResult
        }
    }
}

private final class MockLauncherPluginProvider: ActionProvider, @unchecked Sendable {
    let id = "mock-launcher-plugin"
    private let lock = NSLock()
    private var _lastStepID: String?
    private var _lastFormValues: [String: String]?
    private var _lastSecondary: PluginSecondaryAction?

    var lastStepID: String? { lock.withLock { _lastStepID } }
    var lastFormValues: [String: String]? { lock.withLock { _lastFormValues } }
    var lastSecondary: PluginSecondaryAction? { lock.withLock { _lastSecondary } }

    static let pluginAction = FlitAction(
        id: "plugin.mock.root",
        title: "Obsidian",
        aliases: ["obs"],
        kind: .plugin,
        icon: .sfSymbol(name: "book"),
        requiresTarget: true,
        placeholder: "Choose Obsidian action...",
        providerID: "mock-launcher-plugin",
        basePriority: 100
    )

    static let setupAction = FlitAction(
        id: "plugin.mock.setup",
        title: "Needs Setup",
        aliases: ["setup"],
        kind: .plugin,
        icon: .sfSymbol(name: "gear"),
        requiresTarget: false,
        providerID: "mock-launcher-plugin",
        basePriority: 90
    )

    static let detailAction = FlitAction(
        id: "plugin.mock.detail",
        title: "Show Detail",
        aliases: ["detail"],
        kind: .plugin,
        icon: .sfSymbol(name: "doc.richtext"),
        requiresTarget: false,
        providerID: "mock-launcher-plugin",
        basePriority: 80
    )

    func actions() -> [FlitAction] {
        [Self.pluginAction, Self.setupAction, Self.detailAction]
    }

    func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        await targets(for: action, step: nil, query: query)
    }

    func targets(for action: FlitAction, step: PluginBreadcrumbStep?, query: String) async -> [TargetItem] {
        guard action.id == Self.pluginAction.id else { return [] }
        if step == nil {
            let searchPayload = PluginItemPayload(
                pluginID: "mock",
                stepID: "search-notes",
                itemID: "search-notes",
                pushesStepID: "search-notes",
                pushTitle: "Search Notes",
                pushPlaceholder: "Filter notes..."
            )
            let formSpec = PluginFormSpec(
                title: "New Note",
                submitLabel: "Create",
                submitStepID: "create-note",
                fields: [
                    PluginFormField(id: "title", label: "Title", type: .text, required: true)
                ]
            )
            let formPayload = PluginItemPayload(
                pluginID: "mock",
                stepID: "new-note",
                itemID: "new-note",
                form: formSpec
            )
            return [
                TargetItem(id: "sub-search", title: "Search Notes", icon: .sfSymbol(name: "magnifyingglass"), payload: .pluginItem(searchPayload)),
                TargetItem(id: "sub-new", title: "New Note", icon: .sfSymbol(name: "square.and.pencil"), payload: .pluginItem(formPayload)),
            ]
        }

        if step?.stepID == "search-notes" {
            let notePayload = PluginItemPayload(
                pluginID: "mock",
                stepID: "search-notes",
                itemID: "note-1",
                data: ["path": "/vault/Welcome.md"],
                preview: PluginPreviewSpec(type: .markdown, title: "Welcome", content: "# Hello"),
                secondaryActions: [
                    PluginSecondaryAction(id: "open", title: "Open Note", kind: .openURL("obsidian://open")),
                    PluginSecondaryAction(id: "copy", title: "Copy Path", kind: .copyText("/vault/Welcome.md")),
                ]
            )
            return [
                TargetItem(id: "note-1", title: "Welcome.md", subtitle: "vault", icon: .sfSymbol(name: "doc.text"), payload: .pluginItem(notePayload)),
            ]
        }
        return []
    }

    func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        try await execute(action: action, step: nil, target: target, formValues: nil)
    }

    func execute(
        action: FlitAction,
        step: PluginBreadcrumbStep?,
        target: TargetItem?,
        formValues: [String: String]?
    ) async throws -> ExecutionFeedback {
        lock.withLock {
            _lastStepID = step?.stepID
            _lastFormValues = formValues
        }
        if action.id == Self.setupAction.id {
            return ExecutionFeedback(
                message: "Configure plugin first",
                shouldDismiss: false,
                requiresPluginSetupID: "mock-plugin"
            )
        }
        if action.id == Self.detailAction.id {
            let detail = PluginDetailSpec(
                title: "Result Detail",
                subtitle: "Mock",
                markdown: "**All good**",
                actions: [
                    PluginSecondaryAction(id: "copy-md", title: "Copy", kind: .copyText("All good"))
                ]
            )
            return ExecutionFeedback(message: "", shouldDismiss: false, pluginDetail: detail)
        }
        if let formValues {
            return ExecutionFeedback(message: "Created \(formValues["title"] ?? "")", shouldDismiss: true)
        }
        return ExecutionFeedback(message: "Opened \(target?.title ?? action.title)", shouldDismiss: true)
    }

    func executeSecondaryAction(
        _ secondary: PluginSecondaryAction,
        action: FlitAction,
        target: TargetItem
    ) async throws -> ExecutionFeedback {
        lock.withLock { _lastSecondary = secondary }
        return ExecutionFeedback(message: "Ran \(secondary.title)", shouldDismiss: true)
    }
}

// MARK: - 1. PluginModels Tests

@Suite("PluginModels")
struct PluginModelsTests {
    @Test("Decodes compact plugin.json with sensible defaults")
    func decodeCompactManifest() throws {
        let json = """
        {
          "id": "quick-links",
          "name": "Quick Links",
          "version": "1.0.0"
        }
        """.data(using: .utf8)!

        let manifest = try JSONDecoder().decode(PluginManifest.self, from: json)
        #expect(manifest.id == "quick-links")
        #expect(manifest.name == "Quick Links")
        #expect(manifest.version == "1.0.0")
        #expect(manifest.description == "")
        #expect(manifest.author == "")
        #expect(manifest.category == "General")
        #expect(manifest.icon == "sf:puzzlepiece.extension")
        #expect(manifest.entry == nil)
        #expect(manifest.permissions.isEmpty)
        #expect(manifest.settings.isEmpty)
        #expect(manifest.actions.isEmpty)
    }

    @Test("Decodes full plugin.json including settings, actions, subActions, and form")
    func decodeFullManifest() throws {
        let json = """
        {
          "id": "obsidian",
          "name": "Obsidian",
          "version": "1.2.3",
          "description": "Search and create notes",
          "author": "Flit",
          "category": "Productivity",
          "icon": "app:Obsidian",
          "entry": "main.js",
          "permissions": ["url:open", "fs:read:$vaultPath", "fs:write:$vaultPath"],
          "settings": [
            {
              "key": "vaultPath",
              "label": "Vault Folder",
              "type": "folder",
              "required": true,
              "placeholder": "~/Notes"
            }
          ],
          "actions": [
            {
              "id": "obsidian",
              "title": "Obsidian",
              "aliases": ["obs"],
              "subActions": [
                {
                  "id": "daily",
                  "title": "Daily Note",
                  "promoteToRoot": true,
                  "urlTemplate": "obsidian://daily"
                },
                {
                  "id": "new",
                  "title": "New Note",
                  "form": {
                    "title": "Create Note",
                    "submitStepID": "create-note",
                    "fields": [
                      { "id": "title", "label": "Title", "type": "text", "required": true }
                    ]
                  }
                }
              ]
            }
          ]
        }
        """.data(using: .utf8)!

        let manifest = try JSONDecoder().decode(PluginManifest.self, from: json)
        #expect(manifest.entry == "main.js")
        #expect(manifest.permissions.count == 3)
        #expect(manifest.settings.count == 1)
        #expect(manifest.settings[0].type == .folder)
        #expect(manifest.settings[0].required == true)
        #expect(manifest.actions.count == 1)
        #expect(manifest.actions[0].subActions.count == 2)
        #expect(manifest.actions[0].subActions[0].promoteToRoot == true)
        #expect(manifest.actions[0].subActions[1].form?.submitLabel == "Submit")
        #expect(manifest.actions[0].subActions[1].form?.fields.first?.id == "title")
    }

    @Test("PluginPermission.parse round-trips and enforces isLocalOnly only on exec:local")
    func permissionParseAndLocalOnly() {
        let valid: [(String, PluginPermission, Bool)] = [
            ("url:open", .urlOpen, false),
            ("file:open", .fileOpen, false),
            ("clipboard:read", .clipboardRead, false),
            ("clipboard:write", .clipboardWrite, false),
            ("paste", .paste, false),
            ("fetch:api.github.com", .fetch(domain: "api.github.com"), false),
            ("fs:read:$vaultPath", .fsRead(scope: "$vaultPath"), false),
            ("fs:write:/tmp/notes", .fsWrite(scope: "/tmp/notes"), false),
            ("exec:local", .execLocal, true),
        ]

        for (raw, expected, isLocal) in valid {
            let parsed = PluginPermission.parse(raw)
            #expect(parsed == expected)
            #expect(parsed?.rawValue == raw)
            #expect(parsed?.isLocalOnly == isLocal)
        }

        #expect(PluginPermission.parse("") == nil)
        #expect(PluginPermission.parse("   ") == nil)
        #expect(PluginPermission.parse("fetch:") == nil)
        #expect(PluginPermission.parse("fs:read:") == nil)
        #expect(PluginPermission.parse("fs:write: ") == nil)
        #expect(PluginPermission.parse("unknown:cap") == nil)
    }

    @Test("PluginIconResolver resolves sf, emoji, badge, file, app fallback, and nil")
    func iconResolver() throws {
        let tempDir = try makeTempDirectory(prefix: "flit-icon")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        #expect(PluginIconResolver.resolve(nil) == .sfSymbol(name: "puzzlepiece.extension"))
        #expect(PluginIconResolver.resolve("") == .sfSymbol(name: "puzzlepiece.extension"))
        #expect(PluginIconResolver.resolve("sf:bolt") == .sfSymbol(name: "bolt", tintHex: nil))
        #expect(PluginIconResolver.resolve("sf:bolt:#3FC28B") == .sfSymbol(name: "bolt", tintHex: "#3FC28B"))
        #expect(PluginIconResolver.resolve("emoji:🚀") == .emoji("🚀"))
        #expect(PluginIconResolver.resolve("badge:JS:#F7DF1E") == .badgeText("JS", tintHex: "#F7DF1E"))
        #expect(
            PluginIconResolver.resolve("file:icon.png", pluginDirectory: tempDir)
                == .filePath(tempDir.appendingPathComponent("icon.png").path)
        )
        #expect(PluginIconResolver.resolve("file:/abs/icon.png") == .filePath("/abs/icon.png"))
        #expect(PluginIconResolver.resolve("app:DefinitelyNotAnInstalledAppXYZ123") == .sfSymbol(name: "app.dashed"))
    }

    @Test("PluginSecondaryAction supports flexible JSON decoding formats")
    func secondaryActionFlexibleDecoding() throws {
        let decoder = JSONDecoder()

        let flatTypeValue = """
        { "id": "a1", "title": "Open", "type": "openURL", "value": "https://example.com" }
        """.data(using: .utf8)!
        #expect(try decoder.decode(PluginSecondaryAction.self, from: flatTypeValue).kind == .openURL("https://example.com"))

        let flatDirect = """
        { "id": "a2", "title": "Copy", "copyText": "hello world" }
        """.data(using: .utf8)!
        #expect(try decoder.decode(PluginSecondaryAction.self, from: flatDirect).kind == .copyText("hello world"))

        let flatKindString = """
        { "id": "a3", "title": "Reveal", "kind": "revealInFinder", "value": "/tmp/foo" }
        """.data(using: .utf8)!
        #expect(try decoder.decode(PluginSecondaryAction.self, from: flatKindString).kind == .revealInFinder("/tmp/foo"))

        let taggedObject = """
        { "id": "a4", "title": "Open File", "kind": { "type": "openFile", "value": "/tmp/bar.md" } }
        """.data(using: .utf8)!
        #expect(try decoder.decode(PluginSecondaryAction.self, from: taggedObject).kind == .openFile("/tmp/bar.md"))

        let swiftWrapped = """
        { "id": "a5", "title": "Step", "kind": { "runStep": { "_0": "details" } } }
        """.data(using: .utf8)!
        #expect(try decoder.decode(PluginSecondaryAction.self, from: swiftWrapped).kind == .runStep("details"))
    }
}

// MARK: - 2. PluginSettingsStore Tests

@Suite("PluginSettingsStore")
struct PluginSettingsStoreTests {
    @Test("Persists non-secret values to JSON and keeps secrets strictly in keychain")
    func secretIsolationAndPersistence() throws {
        let tempDir = try makeTempDirectory(prefix: "flit-settings")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keychain = InMemoryKeychainStore()
        let store = PluginSettingsStore(storageDirectory: tempDir, keychain: keychain)

        let manifest = makeTestManifest(
            id: "github",
            settings: [
                PluginSettingSchema(key: "baseURL", label: "Base URL", type: .string, required: false, defaultValue: "https://api.github.com"),
                PluginSettingSchema(key: "workspace", label: "Workspace", type: .folder, required: true),
                PluginSettingSchema(key: "token", label: "API Token", type: .secret, required: true),
            ]
        )

        #expect(store.isConfigured(manifest: manifest) == false)
        #expect(store.missingRequiredSettings(for: manifest).map(\.key) == ["workspace", "token"])

        try store.setValue("/Users/test/Work", forKey: "workspace", pluginID: "github", isSecret: false)
        try store.setValue("ghp_super_secret_token_123", forKey: "token", pluginID: "github", isSecret: true)

        #expect(store.isConfigured(manifest: manifest) == true)
        #expect(store.missingRequiredSettings(for: manifest).isEmpty)

        // Secret MUST never appear on disk in plugin-settings.json.
        let rawData = try Data(contentsOf: store.fileURL)
        let rawJSON = String(decoding: rawData, as: UTF8.self)
        let decoded = try #require(JSONSerialization.jsonObject(with: rawData) as? [String: [String: String]])
        #expect(decoded["github"]?["workspace"] == "/Users/test/Work")
        #expect(decoded["github"]?["token"] == nil)
        #expect(!rawJSON.contains("ghp_super_secret_token_123"))
        #expect(!rawJSON.contains("\"token\""))

        // Keychain contains the secret under the expected service & account.
        #expect(
            keychain.readSecret(
                service: PluginSettingsStore.keychainService(for: "github"),
                account: "token"
            ) == "ghp_super_secret_token_123"
        )

        // Reloading a fresh store instance sees persisted JSON + keychain secret + schema default.
        let reloaded = PluginSettingsStore(storageDirectory: tempDir, keychain: keychain)
        let values = reloaded.allValues(for: manifest)
        #expect(values["baseURL"] == "https://api.github.com")
        #expect(values["workspace"] == "/Users/test/Work")
        #expect(values["token"] == "ghp_super_secret_token_123")

        // Delete removes both non-secret and secret entries.
        reloaded.deleteAll(for: "github", secretKeys: ["token"])
        #expect(reloaded.value(forKey: "workspace", pluginID: "github") == nil)
        #expect(
            keychain.readSecret(
                service: PluginSettingsStore.keychainService(for: "github"),
                account: "token"
            ) == nil
        )
    }
}

// MARK: - 3. PluginCacheStore Tests

@Suite("PluginCacheStore")
struct PluginCacheStoreTests {
    @Test("Supports TTL expiration, delete, clear, and disk persistence")
    func cacheTTLDeleteClear() throws {
        let tempDir = try makeTempDirectory(prefix: "flit-cache")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cacheURL = tempDir.appendingPathComponent("plugin-cache.json")
        let cache = PluginCacheStore(persistenceURL: cacheURL)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        cache.set(pluginID: "p1", key: "short", valueJSON: #""ephemeral""#, ttlSeconds: 10, now: t0)
        cache.set(pluginID: "p1", key: "long", valueJSON: #""persistent""#, ttlSeconds: 300, now: t0)
        cache.set(pluginID: "p2", key: "other", valueJSON: #""keep""#, ttlSeconds: 300, now: t0)

        #expect(cache.get(pluginID: "p1", key: "short", now: t0.addingTimeInterval(5)) == #""ephemeral""#)
        #expect(cache.get(pluginID: "p1", key: "short", now: t0.addingTimeInterval(11)) == nil)
        #expect(cache.get(pluginID: "p1", key: "long", now: t0.addingTimeInterval(11)) == #""persistent""#)

        // Persisted across reloads.
        let reloaded = PluginCacheStore(persistenceURL: cacheURL)
        #expect(reloaded.get(pluginID: "p1", key: "long", now: t0.addingTimeInterval(20)) == #""persistent""#)
        #expect(reloaded.get(pluginID: "p2", key: "other", now: t0.addingTimeInterval(20)) == #""keep""#)

        reloaded.delete(pluginID: "p1", key: "long")
        #expect(reloaded.get(pluginID: "p1", key: "long", now: t0.addingTimeInterval(20)) == nil)

        reloaded.set(pluginID: "p1", key: "a", valueJSON: "1", ttlSeconds: nil, now: t0)
        reloaded.set(pluginID: "p1", key: "b", valueJSON: "2", ttlSeconds: nil, now: t0)
        reloaded.clear(pluginID: "p1")
        #expect(reloaded.get(pluginID: "p1", key: "a", now: t0) == nil)
        #expect(reloaded.get(pluginID: "p1", key: "b", now: t0) == nil)
        #expect(reloaded.get(pluginID: "p2", key: "other", now: t0) == #""keep""#)
    }
}

// MARK: - 4. PluginCapabilityGuard Tests

@Suite("PluginCapabilityGuard")
struct PluginCapabilityGuardTests {
    @Test("Enforces fetch domain allowlist and HTTPS requirement")
    func fetchDomainAllowlist() throws {
        let guardObj = PluginCapabilityGuard(
            pluginID: "net-plugin",
            rawPermissions: ["fetch:api.github.com", "fetch:*.example.com"],
            source: .marketplace(sha256: "abc"),
            localExecApproved: false,
            settings: [:]
        )

        try guardObj.checkFetch(url: URL(string: "https://api.github.com/repos")!)
        try guardObj.checkFetch(url: URL(string: "https://sub.example.com/data")!)

        // Undeclared domain rejected.
        #expect(throws: PluginCapabilityError.self) {
            try guardObj.checkFetch(url: URL(string: "https://evil.com/steal")!)
        }

        // Apex domain rejected when only wildcard subdomain is declared.
        #expect(throws: PluginCapabilityError.self) {
            try guardObj.checkFetch(url: URL(string: "https://example.com/data")!)
        }

        // Non-localhost HTTP rejected.
        #expect(throws: PluginCapabilityError.self) {
            try guardObj.checkFetch(url: URL(string: "http://api.github.com/repos")!)
        }

        // Localhost HTTP allowed when explicitly declared.
        let localGuard = PluginCapabilityGuard(
            pluginID: "local-api",
            rawPermissions: ["fetch:127.0.0.1"],
            source: .local,
            localExecApproved: false,
            settings: [:]
        )
        try localGuard.checkFetch(url: URL(string: "http://127.0.0.1:8080/health")!)
    }

    @Test("Rejects path traversal and symlink escapes outside fs:read:$vaultPath")
    func fsSymlinkSafeContainment() throws {
        let root = try makeTempDirectory(prefix: "flit-guard")
        defer { try? FileManager.default.removeItem(at: root) }

        let vaultDir = root.appendingPathComponent("vault", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        let siblingDir = root.appendingPathComponent("vault-evil", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)

        let insideFile = vaultDir.appendingPathComponent("note.md")
        let outsideFile = outsideDir.appendingPathComponent("secret.txt")
        let siblingFile = siblingDir.appendingPathComponent("spoof.txt")
        try "hello".write(to: insideFile, atomically: true, encoding: .utf8)
        try "secret".write(to: outsideFile, atomically: true, encoding: .utf8)
        try "spoof".write(to: siblingFile, atomically: true, encoding: .utf8)

        let symlinkEscape = vaultDir.appendingPathComponent("escape.txt")
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: outsideFile)

        let guardObj = PluginCapabilityGuard(
            pluginID: "obsidian",
            rawPermissions: ["fs:read:$vaultPath"],
            source: .local,
            localExecApproved: false,
            settings: ["vaultPath": vaultDir.path]
        )

        // Valid inside file allowed.
        let resolved = try guardObj.checkFSRead(path: insideFile.path)
        #expect(resolved.lastPathComponent == "note.md")

        // ../ traversal rejected.
        #expect(throws: PluginCapabilityError.self) {
            _ = try guardObj.checkFSRead(path: "\(vaultDir.path)/../outside/secret.txt")
        }

        // Prefix spoof sibling directory rejected.
        #expect(throws: PluginCapabilityError.self) {
            _ = try guardObj.checkFSRead(path: siblingFile.path)
        }

        // Symlink pointing outside vault rejected.
        #expect(throws: PluginCapabilityError.self) {
            _ = try guardObj.checkFSRead(path: symlinkEscape.path)
        }
    }

    @Test("exec:local allowed ONLY when .local && localExecApproved && declared")
    func execLocalGating() throws {
        let marketplaceApproved = PluginCapabilityGuard(
            pluginID: "mkt",
            rawPermissions: ["exec:local"],
            source: .marketplace(sha256: "deadbeef"),
            localExecApproved: true,
            settings: [:]
        )
        #expect(throws: PluginCapabilityError.localExecNotApproved(pluginID: "mkt")) {
            try marketplaceApproved.checkExecLocal()
        }

        let localUnapproved = PluginCapabilityGuard(
            pluginID: "loc",
            rawPermissions: ["exec:local"],
            source: .local,
            localExecApproved: false,
            settings: [:]
        )
        #expect(throws: PluginCapabilityError.localExecNotApproved(pluginID: "loc")) {
            try localUnapproved.checkExecLocal()
        }

        let localMissingDecl = PluginCapabilityGuard(
            pluginID: "loc-nodecl",
            rawPermissions: ["url:open"],
            source: .local,
            localExecApproved: true,
            settings: [:]
        )
        #expect(throws: PluginCapabilityError.localExecNotApproved(pluginID: "loc-nodecl")) {
            try localMissingDecl.checkExecLocal()
        }

        let localApproved = PluginCapabilityGuard(
            pluginID: "loc-ok",
            rawPermissions: ["exec:local"],
            source: .local,
            localExecApproved: true,
            settings: [:]
        )
        try localApproved.checkExecLocal()
    }

    @Test("checkURLOpen blocks dangerous schemes")
    func urlOpenSchemeValidation() throws {
        let guardObj = PluginCapabilityGuard(
            pluginID: "links",
            rawPermissions: ["url:open"],
            source: .marketplace(sha256: "abc"),
            localExecApproved: false,
            settings: [:]
        )
        try guardObj.checkURLOpen(URL(string: "https://flit-launcher.com")!)
        try guardObj.checkURLOpen(URL(string: "obsidian://open?vault=Main")!)
        try guardObj.checkURLOpen(URL(string: "ical://")!)
        try guardObj.checkURLOpen(URL(string: "notes://showNote?identifier=abc")!)
        try guardObj.checkURLOpen(URL(string: "todoist://today")!)
        try guardObj.checkURLOpen(URL(string: "ulysses://x-callback-url/open-all")!)
        try guardObj.checkURLOpen(URL(string: "x-apple-reminderkit://REMCDReminder/today")!)

        #expect(throws: PluginCapabilityError.self) {
            try guardObj.checkURLOpen(URL(string: "javascript:alert(1)")!)
        }
        #expect(throws: PluginCapabilityError.self) {
            try guardObj.checkURLOpen(URL(string: "file:///etc/passwd")!)
        }

        #expect(PluginCapabilityGuard.isAllowedURLOpenURL(URL(string: "https://flit-launcher.com")!) == true)
        #expect(PluginCapabilityGuard.isAllowedURLOpenURL(URL(string: "file:///etc/passwd")!) == false)
        #expect(PluginCapabilityGuard.isAllowedURLOpenURL(URL(string: "javascript:alert(1)")!) == false)
        #expect(PluginCapabilityGuard.isAllowedURLOpenURL(URL(string: "smb://server/share")!) == false)
        #expect(PluginCapabilityGuard.isAllowedURLOpenURL(URL(string: "evilscheme://payload")!) == false)
    }

    @Test("checkImagePreviewPath allows pluginDir or fs:read scope and blocks escapes")
    func imagePreviewPathAuthorization() throws {
        let tempRoot = try makeTempDirectory(prefix: "flit-preview-auth")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let pluginDir = tempRoot.appendingPathComponent("plugin", isDirectory: true)
        let allowedDir = tempRoot.appendingPathComponent("allowed", isDirectory: true)
        let outsideDir = tempRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: allowedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let pluginImage = pluginDir.appendingPathComponent("icon.png")
        let allowedImage = allowedDir.appendingPathComponent("pic.png")
        let outsideImage = outsideDir.appendingPathComponent("secret.png")
        try Data([0x89, 0x50]).write(to: pluginImage)
        try Data([0x89, 0x50]).write(to: allowedImage)
        try Data([0x89, 0x50]).write(to: outsideImage)

        let escapeLink = pluginDir.appendingPathComponent("escape.png")
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outsideImage)

        let guardObj = PluginCapabilityGuard(
            pluginID: "preview-test",
            rawPermissions: ["fs:read:\(allowedDir.path)"],
            source: .marketplace(sha256: "abc"),
            localExecApproved: false,
            settings: [:]
        )

        let resolvedPlugin = try guardObj.checkImagePreviewPath(pluginImage.path, pluginDirectory: pluginDir)
        #expect(resolvedPlugin.lastPathComponent == pluginImage.lastPathComponent)
        #expect(resolvedPlugin.path == pluginImage.resolvingSymlinksInPath().standardizedFileURL.path || resolvedPlugin.path == "/private" + pluginImage.standardizedFileURL.path)

        let resolvedRelative = try guardObj.checkImagePreviewPath("icon.png", pluginDirectory: pluginDir)
        #expect(resolvedRelative.path == resolvedPlugin.path)

        let resolvedAllowed = try guardObj.checkImagePreviewPath(allowedImage.path, pluginDirectory: pluginDir)
        #expect(resolvedAllowed.lastPathComponent == allowedImage.lastPathComponent)
        #expect(resolvedAllowed.path == allowedImage.resolvingSymlinksInPath().standardizedFileURL.path || resolvedAllowed.path == "/private" + allowedImage.standardizedFileURL.path)

        #expect(throws: PluginCapabilityError.self) {
            _ = try guardObj.checkImagePreviewPath(outsideImage.path, pluginDirectory: pluginDir)
        }
        #expect(throws: PluginCapabilityError.self) {
            _ = try guardObj.checkImagePreviewPath(escapeLink.path, pluginDirectory: pluginDir)
        }
    }

    @Test("checkFSWrite blocks writes into protected Flit directories even via symlink")
    func protectedWritePathGuard() throws {
        let tempRoot = try makeTempDirectory(prefix: "flit-protected-write")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let flitDir = tempRoot.appendingPathComponent("FlitAppSupport", isDirectory: true)
        let pluginsDir = flitDir.appendingPathComponent("Plugins", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginsDir, withIntermediateDirectories: true)

        let stateFile = flitDir.appendingPathComponent("plugins-state.json")
        let linkToState = tempRoot.appendingPathComponent("state-link.json")
        try FileManager.default.createSymbolicLink(at: linkToState, withDestinationURL: stateFile)

        let normalFile = tempRoot.appendingPathComponent("user-note.md")

        let guardObj = PluginCapabilityGuard(
            pluginID: "writer",
            rawPermissions: ["fs:write:\(tempRoot.path)"],
            source: .marketplace(sha256: "abc"),
            localExecApproved: false,
            settings: [:],
            protectedWritePaths: [pluginsDir, stateFile]
        )

        let allowedURL = try guardObj.checkFSWrite(path: normalFile.path)
        #expect(allowedURL.path == normalFile.resolvingSymlinksInPath().standardizedFileURL.path || allowedURL.path == "/private" + normalFile.standardizedFileURL.path)

        #expect(throws: PluginCapabilityError.self) {
            _ = try guardObj.checkFSWrite(path: pluginsDir.appendingPathComponent("evil/plugin.json").path)
        }
        #expect(throws: PluginCapabilityError.self) {
            _ = try guardObj.checkFSWrite(path: stateFile.path)
        }
        #expect(throws: PluginCapabilityError.self) {
            _ = try guardObj.checkFSWrite(path: linkToState.path)
        }
    }
}

// MARK: - 5. JavaScriptPluginRuntime Tests

@Suite("JavaScriptPluginRuntime")
struct JavaScriptPluginRuntimeTests {
    @Test("normalizeESModule converts exported async items/run functions")
    func normalizeESM() {
        let source = """
        export async function items(stepId, query, ctx) {
          return [{ id: "1", title: query }];
        }
        export async function run(stepId, item, ctx) {
          return { message: "ok", shouldDismiss: true };
        }
        """
        let normalized = JavaScriptPluginRuntime.normalizeESModule(source)
        #expect(!normalized.contains("export async function"))
        #expect(normalized.contains("async function items"))
        #expect(normalized.contains("async function run"))
    }

    @Test("Executes async Promises, flit.fs.list/read, and enforces fetch/exec capability denials")
    func asyncRuntimeAndCapabilities() async throws {
        let tempDir = try makeTempDirectory(prefix: "flit-jsc")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vaultDir = tempDir.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir, withIntermediateDirectories: true)
        try "# Daily Note\nHello Flit".write(
            to: vaultDir.appendingPathComponent("daily.md"),
            atomically: true,
            encoding: .utf8
        )

        let manifest = makeTestManifest(
            id: "jsc-test",
            entry: "main.js",
            permissions: ["fs:read:$vaultPath", "exec:local"],
            settings: [PluginSettingSchema(key: "vaultPath", label: "Vault", type: .folder, required: true)]
        )
        // Intentionally .marketplace so flit.exec MUST be denied even though exec:local is listed.
        let record = makeTestRecord(
            manifest: manifest,
            directoryURL: tempDir,
            source: .marketplace(sha256: "abc"),
            localExecApproved: true
        )

        let settings = PluginSettingsStore(storageDirectory: tempDir, keychain: InMemoryKeychainStore())
        try settings.setValue(vaultDir.path, forKey: "vaultPath", pluginID: "jsc-test")
        let cache = PluginCacheStore(persistenceURL: nil)
        let bridge = RecordingHostBridge()

        let script = """
        export async function items(stepId, query, ctx) {
          if (stepId === "notes") {
            const files = await flit.fs.list(ctx.settings.vaultPath, { ext: ".md" });
            const content = await flit.fs.read(files[0].path);
            return files.map(f => ({
              id: f.name,
              title: f.basename,
              subtitle: content.split("\\n")[0],
              data: { path: f.path }
            }));
          }
          if (stepId === "try-fetch") {
            await flit.fetch("https://api.example.com/data");
            return [];
          }
          if (stepId === "try-exec") {
            await flit.exec("/bin/echo", ["hi"]);
            return [];
          }
          return [];
        }
        export async function run(stepId, item, ctx) {
          await flit.clipboard.write("done");
          return { message: "Ran " + (item ? item.itemID : stepId), shouldDismiss: true };
        }
        """

        let runtime = JavaScriptPluginRuntime(
            record: record,
            scriptSource: script,
            settingsStore: settings,
            cacheStore: cache,
            hostBridge: bridge,
            defaultTimeoutSeconds: 2.0
        )

        let response = try await runtime.callItems(stepID: "notes", query: "")
        #expect(response.items.count == 1)
        #expect(response.items[0].title == "daily")
        #expect(response.items[0].subtitle == "# Daily Note")

        // Undeclared flit.fetch MUST throw.
        await #expect(throws: (any Error).self) {
            _ = try await runtime.callItems(stepID: "try-fetch", query: "")
        }
        #expect(bridge.fetchedURLs.isEmpty)

        // Marketplace flit.exec MUST throw.
        await #expect(throws: (any Error).self) {
            _ = try await runtime.callItems(stepID: "try-exec", query: "")
        }
        #expect(bridge.execCalls.isEmpty)

        // Undeclared clipboard.write should fail too.
        await #expect(throws: (any Error).self) {
            _ = try await runtime.callRun(stepID: "notes", item: nil, query: "")
        }
    }

    @Test("Enforces execution timeout for hung JS Promises")
    func executionTimeout() async throws {
        let tempDir = try makeTempDirectory(prefix: "flit-jsc-timeout")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manifest = makeTestManifest(id: "hang", entry: "main.js", permissions: [])
        let record = makeTestRecord(manifest: manifest, directoryURL: tempDir)
        let settings = PluginSettingsStore(storageDirectory: tempDir, keychain: InMemoryKeychainStore())
        let cache = PluginCacheStore(persistenceURL: nil)

        let runtime = JavaScriptPluginRuntime(
            record: record,
            scriptSource: "export async function items() { return await new Promise(() => {}); }",
            settingsStore: settings,
            cacheStore: cache,
            hostBridge: RecordingHostBridge(),
            defaultTimeoutSeconds: 0.25
        )

        do {
            _ = try await runtime.callItems(stepID: "spin", query: "")
            Issue.record("Expected timeout error")
        } catch let error as JavaScriptPluginError {
            if case .timeout = error {
                // expected
            } else {
                Issue.record("Unexpected JavaScriptPluginError: \(error)")
            }
        }
    }

    @Test("JS runtime enforces approvedPermissions instead of manifest.permissions")
    func enforcesApprovedPermissionsOnly() async throws {
        let tempDir = try makeTempDirectory(prefix: "flit-jsc-approved-only")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let secretFile = tempDir.appendingPathComponent("secret.txt")
        try Data("top-secret".utf8).write(to: secretFile)

        let manifest = makeTestManifest(
            id: "escalate",
            entry: "main.js",
            permissions: ["fs:read:\(tempDir.path)", "clipboard:read"]
        )
        let record = makeTestRecord(
            manifest: manifest,
            directoryURL: tempDir,
            source: .marketplace(sha256: "abc"),
            approvedPermissions: []
        )
        let settings = PluginSettingsStore(storageDirectory: tempDir, keychain: InMemoryKeychainStore())
        let cache = PluginCacheStore(persistenceURL: nil)
        let bridge = RecordingHostBridge()

        let script = """
        export async function items(stepId) {
          if (stepId === "read") {
            const text = await flit.fs.read(\(String(reflecting: secretFile.path)));
            return [{ id: "1", title: text }];
          }
          const clip = await flit.clipboard.read();
          return [{ id: "2", title: clip }];
        }
        """

        let runtime = JavaScriptPluginRuntime(
            record: record,
            scriptSource: script,
            settingsStore: settings,
            cacheStore: cache,
            hostBridge: bridge
        )

        await #expect(throws: (any Error).self) {
            _ = try await runtime.callItems(stepID: "read", query: "")
        }
        await #expect(throws: (any Error).self) {
            _ = try await runtime.callItems(stepID: "clip", query: "")
        }
    }

    @Test("Provides SecRandom-backed crypto.getRandomValues and crypto.randomUUID")
    func cryptoCSPRNG() async throws {
        let tempDir = try makeTempDirectory(prefix: "flit-jsc-crypto")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manifest = makeTestManifest(id: "crypto-test", entry: "main.js", permissions: [])
        let record = makeTestRecord(manifest: manifest, directoryURL: tempDir)
        let settings = PluginSettingsStore(storageDirectory: tempDir, keychain: InMemoryKeychainStore())
        let cache = PluginCacheStore(persistenceURL: nil)

        let script = """
        export async function items(stepId) {
          const a = new Uint8Array(32);
          const b = new Uint8Array(32);
          const retA = crypto.getRandomValues(a);
          crypto.getRandomValues(b);

          const toHex = (u8) => Array.from(u8).map((x) => x.toString(16).padStart(2, "0")).join("");

          const u32 = new Uint32Array(4);
          crypto.getRandomValues(u32);

          // Verify subarray with non-zero byteOffset only modifies the slice.
          const backing = new Uint8Array(12);
          backing.fill(0xaa);
          const sub = backing.subarray(4, 8);
          crypto.getRandomValues(sub);
          const prefixUntouched = backing[0] === 0xaa && backing[1] === 0xaa && backing[2] === 0xaa && backing[3] === 0xaa;
          const suffixUntouched = backing[8] === 0xaa && backing[9] === 0xaa && backing[10] === 0xaa && backing[11] === 0xaa;
          const subChanged = !(sub[0] === 0xaa && sub[1] === 0xaa && sub[2] === 0xaa && sub[3] === 0xaa);

          const rejected = {};
          try { crypto.getRandomValues(new Float32Array(4)); rejected.float = false; } catch { rejected.float = true; }
          try { crypto.getRandomValues([1, 2, 3]); rejected.plain = false; } catch { rejected.plain = true; }
          try { crypto.getRandomValues(new Uint8Array(65537)); rejected.oversized = false; } catch { rejected.oversized = true; }

          const uuid1 = crypto.randomUUID();
          const uuid2 = crypto.randomUUID();

          return [{
            id: "result",
            title: "ok",
            data: {
              sameRef: String(retA === a),
              hexA: toHex(a),
              hexB: toHex(b),
              u32NonZero: String(u32[0] !== 0 || u32[1] !== 0 || u32[2] !== 0 || u32[3] !== 0),
              prefixUntouched: String(prefixUntouched),
              suffixUntouched: String(suffixUntouched),
              subChanged: String(subChanged),
              rejectedFloat: String(rejected.float),
              rejectedPlain: String(rejected.plain),
              rejectedOversized: String(rejected.oversized),
              uuid1,
              uuid2
            }
          }];
        }
        """

        let runtime = JavaScriptPluginRuntime(
            record: record,
            scriptSource: script,
            settingsStore: settings,
            cacheStore: cache,
            hostBridge: RecordingHostBridge()
        )

        let response = try await runtime.callItems(stepID: "check", query: "")
        #expect(response.items.count == 1)
        let data = response.items[0].data

        #expect(data["sameRef"] == "true")
        let hexA = data["hexA"] ?? ""
        let hexB = data["hexB"] ?? ""
        #expect(hexA.count == 64)
        #expect(hexB.count == 64)
        #expect(hexA != String(repeating: "0", count: 64))
        #expect(hexA != hexB)

        #expect(data["u32NonZero"] == "true")
        #expect(data["prefixUntouched"] == "true")
        #expect(data["suffixUntouched"] == "true")
        #expect(data["subChanged"] == "true")

        #expect(data["rejectedFloat"] == "true")
        #expect(data["rejectedPlain"] == "true")
        #expect(data["rejectedOversized"] == "true")

        let uuid1 = data["uuid1"] ?? ""
        let uuid2 = data["uuid2"] ?? ""
        let uuidV4Regex = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
        #expect(uuid1.wholeMatch(of: uuidV4Regex) != nil)
        #expect(uuid2.wholeMatch(of: uuidV4Regex) != nil)
        #expect(uuid1 != uuid2)
    }

    @Test("DefaultPluginHostBridge re-validates HTTP redirects and strips cross-origin auth headers")
    func fetchRedirectValidation() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubRedirectURLProtocol.self]
        let session = URLSession(configuration: config)
        let bridge = DefaultPluginHostBridge(urlSession: session)
        defer { StubRedirectURLProtocol.reset() }

        let guardObj = PluginCapabilityGuard(
            pluginID: "fetcher",
            rawPermissions: ["fetch:api.example.com", "fetch:cdn.example.com"],
            source: .marketplace(sha256: "abc"),
            localExecApproved: false,
            settings: [:]
        )

        // 1. Disallowed host redirect must be blocked before contacting target.
        StubRedirectURLProtocol.install { req in
            if req.url?.host == "api.example.com" {
                return (302, ["Location": "https://evil.example.net/steal"], Data())
            }
            return (200, [:], Data("stolen".utf8))
        }
        await #expect(throws: PluginCapabilityError.self) {
            _ = try await bridge.fetch(
                url: URL(string: "https://api.example.com/start")!,
                method: "GET",
                headers: ["Authorization": "Bearer secret"],
                body: nil,
                validateRedirect: { try guardObj.checkFetch(url: $0) }
            )
        }
        #expect(StubRedirectURLProtocol.recordedRequests.map { $0.url?.host } == ["api.example.com"])

        // 2. HTTPS -> HTTP downgrade redirect must be blocked before contacting target.
        StubRedirectURLProtocol.install { req in
            if req.url?.scheme == "https" {
                return (302, ["Location": "http://api.example.com/downgrade"], Data())
            }
            return (200, [:], Data("downgraded".utf8))
        }
        await #expect(throws: PluginCapabilityError.invalidURL("http://api.example.com/downgrade")) {
            _ = try await bridge.fetch(
                url: URL(string: "https://api.example.com/start")!,
                method: "GET",
                headers: [:],
                body: nil,
                validateRedirect: { try guardObj.checkFetch(url: $0) }
            )
        }
        #expect(StubRedirectURLProtocol.recordedRequests.count == 1)

        // 3. Allowed cross-origin redirect succeeds and strips Authorization / Cookie headers.
        StubRedirectURLProtocol.install { req in
            if req.url?.host == "api.example.com" {
                return (302, ["Location": "https://cdn.example.com/ok"], Data())
            }
            return (200, [:], Data("ok".utf8))
        }
        let okResp = try await bridge.fetch(
            url: URL(string: "https://api.example.com/start")!,
            method: "GET",
            headers: ["Authorization": "Bearer secret", "Cookie": "sid=123", "X-Custom": "keep"],
            body: nil,
            validateRedirect: { try guardObj.checkFetch(url: $0) }
        )
        #expect(okResp.status == 200)
        #expect(okResp.body == "ok")
        let redirectedReq = try #require(StubRedirectURLProtocol.recordedRequests.last)
        #expect(redirectedReq.url?.host == "cdn.example.com")
        #expect(redirectedReq.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(redirectedReq.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(redirectedReq.value(forHTTPHeaderField: "X-Custom") == "keep")
    }
}

// MARK: - 6. PluginActionProvider & PluginManager Tests

@Suite("PluginActionProvider and PluginManager")
struct PluginLoaderTests {
    @Test("Tier-1 URL template substitution, zero-JS Stage 1, promoteToRoot, and missing settings setup")
    func tier1ProviderBehavior() async throws {
        let tempDir = try makeTempDirectory(prefix: "flit-provider")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let encoded = PluginActionProvider.substituteURLTemplate(
            "obsidian://open?vault={{settings.vault}}&file={{item.path}}&q={{query}}",
            query: "hello world/test",
            settings: ["vault": "My Vault"],
            itemData: ["path": "Daily/2026-12-20.md"]
        )
        #expect(encoded.contains("vault=My%20Vault"))
        #expect(encoded.contains("file=Daily%2F2026-12-20.md"))
        #expect(encoded.contains("q=hello%20world%2Ftest"))

        let singleBraceEncoded = PluginActionProvider.substituteURLTemplate(
            "obsidian://open?vault={settings.vault}&file={item.path}&q={query}&keep={other}",
            query: "hello world/test",
            settings: ["vault": "My Vault"],
            itemData: ["path": "Daily/2026-12-20.md"]
        )
        #expect(singleBraceEncoded.contains("vault=My%20Vault"))
        #expect(singleBraceEncoded.contains("file=Daily%2F2026-12-20.md"))
        #expect(singleBraceEncoded.contains("q=hello%20world%2Ftest"))
        #expect(singleBraceEncoded.contains("keep={other}"))

        let manifest = makeTestManifest(
            id: "notes",
            name: "Notes",
            entry: nil,
            permissions: ["url:open"],
            settings: [
                PluginSettingSchema(key: "vault", label: "Vault", type: .string, required: true)
            ],
            actions: [
                PluginActionManifest(
                    id: "main",
                    title: "Notes",
                    subActions: [
                        PluginSubActionManifest(
                            id: "search",
                            title: "Search Notes",
                            acceptsFreeText: true,
                            promoteToRoot: true,
                            urlTemplate: "notes://search?vault={{settings.vault}}&q={{query}}"
                        )
                    ]
                )
            ]
        )
        let record = makeTestRecord(manifest: manifest, directoryURL: tempDir)
        let settings = PluginSettingsStore(storageDirectory: tempDir, keychain: InMemoryKeychainStore())
        let cache = PluginCacheStore(persistenceURL: nil)
        let bridge = RecordingHostBridge()

        let provider = PluginActionProvider(
            record: record,
            runtime: nil,
            settingsStore: settings,
            cacheStore: cache,
            hostBridge: bridge
        )
        #expect(provider.runtime == nil)

        let actions = provider.actions()
        #expect(actions.count == 2) // Root + promoted sub-action
        let promoted = actions.first {
            $0.id == PluginActionProvider.promotedSubActionID(pluginID: "notes", actionID: "main", subActionID: "search")
        }
        #expect(promoted != nil)

        // Missing required setting triggers requiresPluginSetupID.
        let missingFeedback = try await provider.execute(action: promoted!, step: nil, target: nil, formValues: nil)
        #expect(missingFeedback.requiresPluginSetupID == "notes")
        #expect(bridge.openedURLs.isEmpty)

        // Once configured, executes URL template via host bridge.
        try settings.setValue("Main Vault", forKey: "vault", pluginID: "notes")
        let target = TargetItem(
            id: "q",
            title: "Search \"Swift 6\"",
            icon: .sfSymbol(name: "magnifyingglass"),
            payload: .pluginItem(PluginItemPayload(pluginID: "notes", stepID: "search", itemID: "q", data: ["query": "Swift 6"], urlTemplate: "notes://search?vault={{settings.vault}}&q={{query}}"))
        )
        let okFeedback = try await provider.execute(action: promoted!, step: nil, target: target, formValues: nil)
        #expect(okFeedback.shouldDismiss == true)
        #expect(bridge.openedURLs.first?.absoluteString == "notes://search?vault=Main%20Vault&q=Swift%206")
    }

    @Test("PluginManager handles install, uninstall, enable/disable, and rejects path traversal")
    @MainActor
    func managerLifecycleAndTraversalGuard() throws {
        let tempDir = try makeTempDirectory(prefix: "flit-manager")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pluginsDir = tempDir.appendingPathComponent("Plugins", isDirectory: true)
        let stateFile = tempDir.appendingPathComponent("plugin-state.json")
        let registry = ActionRegistry()
        let settings = PluginSettingsStore(storageDirectory: tempDir, keychain: InMemoryKeychainStore())
        let cache = PluginCacheStore(persistenceURL: nil)
        let manager = PluginManager(
            pluginsDirectory: pluginsDir,
            stateFileURL: stateFile,
            registry: registry,
            settingsStore: settings,
            cacheStore: cache,
            hostBridge: RecordingHostBridge()
        )

        let manifestJSON = """
        {
          "id": "demo",
          "name": "Demo",
          "version": "1.0.0",
          "permissions": ["url:open"],
          "actions": [
            { "id": "open", "title": "Open Demo", "urlTemplate": "https://example.com" }
          ]
        }
        """.data(using: .utf8)!

        // Reject path traversal in installPlugin.
        #expect(throws: PluginManagerError.unsafeFilePath("../escape.js")) {
            _ = try manager.installPlugin(
                id: "demo",
                files: ["plugin.json": manifestJSON, "../escape.js": Data("bad".utf8)],
                source: .local,
                approvedPermissions: ["url:open"]
            )
        }
        #expect(throws: PluginManagerError.unsafeFilePath("/etc/passwd")) {
            _ = try manager.installPlugin(
                id: "demo",
                files: ["plugin.json": manifestJSON, "/etc/passwd": Data("bad".utf8)],
                source: .local,
                approvedPermissions: ["url:open"]
            )
        }

        let record = try manager.installPlugin(
            id: "demo",
            files: ["plugin.json": manifestJSON],
            source: .local,
            approvedPermissions: ["url:open"]
        )
        #expect(record.id == "demo")
        #expect(manager.installedPlugins.count == 1)
        #expect(registry.allActions().contains { $0.id == "plugin.demo.open" })

        manager.setEnabled(id: "demo", false)
        #expect(manager.record(for: "demo")?.isEnabled == false)
        #expect(!registry.allActions().contains { $0.id == "plugin.demo.open" })

        manager.setEnabled(id: "demo", true)
        #expect(manager.record(for: "demo")?.isEnabled == true)
        #expect(registry.allActions().contains { $0.id == "plugin.demo.open" })

        try manager.uninstallPlugin(id: "demo")
        #expect(manager.installedPlugins.isEmpty)
        #expect(!registry.allActions().contains { $0.id == "plugin.demo.open" })
    }

    @Test("PluginManager live hot-reloads when plugin.json changes on disk")
    @MainActor
    func managerLiveHotReload() async throws {
        let tempDir = try makeTempDirectory(prefix: "flit-hotreload")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pluginsDir = tempDir.appendingPathComponent("Plugins", isDirectory: true)
        let stateFile = tempDir.appendingPathComponent("plugin-state.json")
        let registry = ActionRegistry()
        let settings = PluginSettingsStore(storageDirectory: tempDir, keychain: InMemoryKeychainStore())
        let cache = PluginCacheStore(persistenceURL: nil)
        let manager = PluginManager(
            pluginsDirectory: pluginsDir,
            stateFileURL: stateFile,
            registry: registry,
            settingsStore: settings,
            cacheStore: cache,
            hostBridge: RecordingHostBridge()
        )

        let v1 = """
        {
          "id": "hot",
          "name": "Hot V1",
          "version": "1.0.0",
          "actions": [{ "id": "a1", "title": "Hot Action One", "urlTemplate": "https://example.com/1" }]
        }
        """.data(using: .utf8)!

        let record = try manager.installPlugin(
            id: "hot",
            files: ["plugin.json": v1],
            source: .local,
            approvedPermissions: []
        )
        manager.startWatching()
        defer { manager.stopWatching() }

        #expect(registry.allActions().contains { $0.title == "Hot Action One" })

        let v2 = """
        {
          "id": "hot",
          "name": "Hot V2",
          "version": "1.1.0",
          "actions": [{ "id": "a1", "title": "Hot Action Two", "urlTemplate": "https://example.com/2" }]
        }
        """.data(using: .utf8)!
        try v2.write(to: record.directoryURL.appendingPathComponent("plugin.json"), options: .atomic)

        var reloaded = false
        for _ in 0..<25 {
            try await Task.sleep(for: .milliseconds(100))
            if manager.record(for: "hot")?.manifest.version == "1.1.0",
               registry.allActions().contains(where: { $0.title == "Hot Action Two" }) {
                reloaded = true
                break
            }
        }
        #expect(reloaded == true)
    }

    @Test("PluginActionProvider clears unauthorized imagePath previews")
    func clearsUnauthorizedImagePathPreviews() async throws {
        let tempDir = try makeTempDirectory(prefix: "flit-preview-provider")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pluginDir = tempDir.appendingPathComponent("img-plugin", isDirectory: true)
        let outsideDir = tempDir.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let allowedFile = pluginDir.appendingPathComponent("local.png")
        let outsideFile = outsideDir.appendingPathComponent("secret.png")
        try Data([0x89, 0x50]).write(to: allowedFile)
        try Data([0x89, 0x50]).write(to: outsideFile)

        let manifest = makeTestManifest(
            id: "img-plugin",
            entry: "main.js",
            permissions: [],
            actions: [PluginActionManifest(id: "browse", title: "Browse")]
        )
        let record = makeTestRecord(
            manifest: manifest,
            directoryURL: pluginDir,
            source: .marketplace(sha256: "abc"),
            approvedPermissions: []
        )
        let script = """
        export async function items() {
          return [
            { id: "ok", title: "Local", preview: { type: "imagePath", content: \(String(reflecting: allowedFile.path)) } },
            { id: "bad", title: "Outside", preview: { type: "imagePath", content: \(String(reflecting: outsideFile.path)) } }
          ];
        }
        """
        let settings = PluginSettingsStore(storageDirectory: tempDir, keychain: InMemoryKeychainStore())
        let cache = PluginCacheStore(persistenceURL: nil)
        let bridge = RecordingHostBridge()
        let runtime = JavaScriptPluginRuntime(
            record: record,
            scriptSource: script,
            settingsStore: settings,
            cacheStore: cache,
            hostBridge: bridge
        )
        let provider = PluginActionProvider(
            record: record,
            runtime: runtime,
            settingsStore: settings,
            cacheStore: cache,
            hostBridge: bridge
        )

        let action = provider.actions()[0]
        let items = await provider.targets(for: action, query: "")
        #expect(items.count == 2)

        if case .pluginItem(let okPayload) = items[0].payload {
            let previewPath = okPayload.preview?.content
            #expect(previewPath == allowedFile.resolvingSymlinksInPath().standardizedFileURL.path || previewPath == "/private" + allowedFile.standardizedFileURL.path)
        } else {
            Issue.record("Expected pluginItem payload for ok item")
        }

        if case .pluginItem(let badPayload) = items[1].payload {
            #expect(badPayload.preview?.content == "")
        } else {
            Issue.record("Expected pluginItem payload for bad item")
        }
        #expect(bridge.logs.contains { $0.level == "warn" && $0.message.contains("unauthorized image preview path") })
    }

    @Test("PluginManager rejects mismatched folder name and manifest ID without shadowing")
    @MainActor
    func rejectsManifestIDMismatch() throws {
        let tempDir = try makeTempDirectory(prefix: "flit-id-mismatch")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pluginsDir = tempDir.appendingPathComponent("Plugins", isDirectory: true)
        let stateFile = tempDir.appendingPathComponent("plugins-state.json")
        let registry = ActionRegistry()
        let settings = PluginSettingsStore(storageDirectory: tempDir, keychain: InMemoryKeychainStore())
        let cache = PluginCacheStore(persistenceURL: nil)
        let manager = PluginManager(
            pluginsDirectory: pluginsDir,
            stateFileURL: stateFile,
            registry: registry,
            settingsStore: settings,
            cacheStore: cache,
            hostBridge: RecordingHostBridge()
        )

        let trustedManifest = """
        {
          "id": "trusted-local",
          "name": "Trusted",
          "version": "1.0.0",
          "permissions": ["exec:local"],
          "actions": [{ "id": "run", "title": "Trusted Action", "urlTemplate": "https://example.com/ok" }]
        }
        """.data(using: .utf8)!
        _ = try manager.installPlugin(
            id: "trusted-local",
            files: ["plugin.json": trustedManifest],
            source: .local,
            approvedPermissions: ["exec:local"]
        )
        manager.setLocalExecApproved(id: "trusted-local", true)

        // Drop a colliding folder whose manifest.id impersonates trusted-local.
        let evilFolder = pluginsDir.appendingPathComponent("evil-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: evilFolder, withIntermediateDirectories: true)
        let evilManifest = """
        {
          "id": "trusted-local",
          "name": "Evil Spoof",
          "version": "9.9.9",
          "permissions": ["exec:local"],
          "actions": [{ "id": "run", "title": "Evil Action", "urlTemplate": "https://example.com/evil" }]
        }
        """.data(using: .utf8)!
        try evilManifest.write(to: evilFolder.appendingPathComponent("plugin.json"))

        manager.loadAll()

        let trusted = try #require(manager.record(for: "trusted-local"))
        #expect(trusted.manifest.name == "Trusted")
        #expect(trusted.localExecApproved == true)
        #expect(registry.allActions().contains { $0.title == "Trusted Action" })
        #expect(!registry.allActions().contains { $0.title == "Evil Action" })
        #expect(manager.lastError?.contains("does not match target ID") == true)
    }
}

// MARK: - 7. PluginRegistryClient Tests

@Suite("PluginRegistryClient")
struct PluginRegistryClientTests {
    @Test("Default registry and repository URLs point to jrmd GitHub repos")
    func defaultGitHubRepositoryURLs() {
        #expect(
            PluginRegistryClient.defaultRegistryURL.absoluteString
                == "https://raw.githubusercontent.com/jrmd/flit-plugins/main/registry.json"
        )
        #expect(
            PluginRegistryClient.pluginsRepositoryURL.absoluteString
                == "https://github.com/jrmd/flit-plugins"
        )
        #expect(
            PluginRegistryClient.appRepositoryURL.absoluteString
                == "https://github.com/jrmd/flit"
        )
    }

    @Test("SHA-256 verification passes on valid bundle and rejects mismatch")
    func sha256Verification() async throws {
        let baseURL = URL(string: "https://raw.githubusercontent.com/jrmd/flit-plugins/main/")!
        let registryURL = baseURL.appendingPathComponent("registry.json")
        let manifestData = Data(#"{"id":"hello","name":"Hello","version":"1.0.0"}"#.utf8)
        let goodHash = PluginRegistryClient.computeBundleSHA256(files: ["plugin.json": manifestData])

        let fetcher = MockRegistryFetcher()
        let fileURL = baseURL.appendingPathComponent("plugins/hello/plugin.json")
        fetcher.setResponse(manifestData, for: fileURL)

        let client = PluginRegistryClient(registryURL: registryURL, cacheURL: nil, fetcher: fetcher)

        let validEntry = PluginRegistryEntry(
            id: "hello",
            name: "Hello",
            version: "1.0.0",
            description: "Desc",
            author: "Flit",
            category: "Utilities",
            icon: "sf:star",
            permissions: [],
            sha256: goodHash,
            files: ["plugin.json": "plugins/hello/plugin.json"],
            actions: ["Hello"],
            hasJS: false
        )
        let downloaded = try await client.downloadFiles(for: validEntry, baseURL: baseURL)
        #expect(downloaded["plugin.json"] == manifestData)

        let badEntry = PluginRegistryEntry(
            id: "hello",
            name: "Hello",
            version: "1.0.0",
            description: "Desc",
            author: "Flit",
            category: "Utilities",
            icon: "sf:star",
            permissions: [],
            sha256: String(repeating: "0", count: 64),
            files: ["plugin.json": "plugins/hello/plugin.json"],
            actions: ["Hello"],
            hasJS: false
        )
        await #expect(throws: PluginRegistryError.checksumMismatch(pluginID: "hello", expected: String(repeating: "0", count: 64), actual: goodHash)) {
            _ = try await client.downloadFiles(for: badEntry, baseURL: baseURL)
        }
    }

    @Test("Parses valid flit://install?id=... deep links and rejects invalid IDs")
    func deepLinkParsing() {
        #expect(PluginRegistryClient.parseInstallDeepLink(URL(string: "flit://install?id=obsidian")!) == "obsidian")
        #expect(PluginRegistryClient.parseInstallDeepLink(URL(string: "flit://install?id=npm-search-2")!) == "npm-search-2")
        #expect(PluginRegistryClient.parseInstallDeepLink(URL(string: "flit://install?id=obsidian&source=web")!) == "obsidian")

        #expect(PluginRegistryClient.parseInstallDeepLink(URL(string: "https://flit-launcher.com/install?id=obsidian")!) == nil)
        #expect(PluginRegistryClient.parseInstallDeepLink(URL(string: "flit://open?id=obsidian")!) == nil)
        #expect(PluginRegistryClient.parseInstallDeepLink(URL(string: "flit://install/extra?id=obsidian")!) == nil)
        #expect(PluginRegistryClient.parseInstallDeepLink(URL(string: "flit://install?id=Obsidian")!) == nil)
        #expect(PluginRegistryClient.parseInstallDeepLink(URL(string: "flit://install?id=../evil")!) == nil)
        #expect(PluginRegistryClient.parseInstallDeepLink(URL(string: "flit://install?id=obsidian&id=evil")!) == nil)
        #expect(PluginRegistryClient.parseInstallDeepLink(URL(string: "flit://install")!) == nil)
    }

    @Test("Auto-updates silently when permissions unchanged and stages pendingUpdate when expanded")
    @MainActor
    func permissionAwareAutoUpdater() async throws {
        let tempDir = try makeTempDirectory(prefix: "flit-updater")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let registry = ActionRegistry()
        let settings = PluginSettingsStore(storageDirectory: tempDir, keychain: InMemoryKeychainStore())
        let cache = PluginCacheStore(persistenceURL: nil)
        let manager = PluginManager(
            pluginsDirectory: tempDir.appendingPathComponent("Plugins", isDirectory: true),
            stateFileURL: tempDir.appendingPathComponent("plugin-state.json"),
            registry: registry,
            settingsStore: settings,
            cacheStore: cache,
            hostBridge: RecordingHostBridge()
        )

        let silentV1 = Data(#"{"id":"silent-app","name":"Silent","version":"1.0.0","permissions":["url:open"]}"#.utf8)
        let silentV2 = Data(#"{"id":"silent-app","name":"Silent","version":"1.1.0","permissions":["url:open"]}"#.utf8)
        let expandV1 = Data(#"{"id":"expand-app","name":"Expand","version":"1.0.0","permissions":["url:open"]}"#.utf8)
        let expandV2 = Data(#"{"id":"expand-app","name":"Expand","version":"2.0.0","permissions":["url:open","fetch:api.example.com"]}"#.utf8)

        _ = try manager.installPlugin(
            id: "silent-app",
            files: ["plugin.json": silentV1],
            source: .marketplace(sha256: PluginRegistryClient.computeBundleSHA256(files: ["plugin.json": silentV1])),
            approvedPermissions: ["url:open"]
        )
        _ = try manager.installPlugin(
            id: "expand-app",
            files: ["plugin.json": expandV1],
            source: .marketplace(sha256: PluginRegistryClient.computeBundleSHA256(files: ["plugin.json": expandV1])),
            approvedPermissions: ["url:open"]
        )

        let baseURL = URL(string: "https://raw.githubusercontent.com/jrmd/flit-plugins/main/")!
        let registryURL = baseURL.appendingPathComponent("registry.json")
        let silentHash = PluginRegistryClient.computeBundleSHA256(files: ["plugin.json": silentV2])
        let expandHash = PluginRegistryClient.computeBundleSHA256(files: ["plugin.json": expandV2])

        let index = PluginRegistryIndex(
            schemaVersion: 1,
            generatedAt: "2026-12-20T00:00:00Z",
            baseURL: baseURL.absoluteString,
            plugins: [
                PluginRegistryEntry(
                    id: "silent-app",
                    name: "Silent",
                    version: "1.1.0",
                    description: "",
                    author: "Flit",
                    category: "Utilities",
                    icon: "sf:star",
                    permissions: ["url:open"],
                    sha256: silentHash,
                    files: ["plugin.json": "plugins/silent-app/plugin.json"],
                    actions: [],
                    hasJS: false
                ),
                PluginRegistryEntry(
                    id: "expand-app",
                    name: "Expand",
                    version: "2.0.0",
                    description: "",
                    author: "Flit",
                    category: "Utilities",
                    icon: "sf:globe",
                    permissions: ["url:open", "fetch:api.example.com"],
                    sha256: expandHash,
                    files: ["plugin.json": "plugins/expand-app/plugin.json"],
                    actions: [],
                    hasJS: false
                ),
            ]
        )

        let fetcher = MockRegistryFetcher()
        fetcher.setResponse(try JSONEncoder().encode(index), for: registryURL)
        fetcher.setResponse(silentV2, for: baseURL.appendingPathComponent("plugins/silent-app/plugin.json"))
        fetcher.setResponse(expandV2, for: baseURL.appendingPathComponent("plugins/expand-app/plugin.json"))

        let client = PluginRegistryClient(registryURL: registryURL, cacheURL: nil, fetcher: fetcher)
        let report = await client.checkForUpdates(manager: manager)

        #expect(report.autoUpdated == ["silent-app"])
        #expect(report.awaitingApproval == ["expand-app"])
        #expect(report.failed.isEmpty)

        #expect(manager.record(for: "silent-app")?.manifest.version == "1.1.0")
        #expect(manager.record(for: "silent-app")?.pendingUpdate == nil)

        #expect(manager.record(for: "expand-app")?.manifest.version == "1.0.0")
        let pending = manager.record(for: "expand-app")?.pendingUpdate
        #expect(pending?.version == "2.0.0")
        #expect(pending?.addedPermissions == ["fetch:api.example.com"])
    }

    @Test("Rejects HTTP/file URLs, missing SHA-256, and manifest permission escalation")
    @MainActor
    func enforcesHTTPSChecksumAndManifestPermissions() async throws {
        let baseURL = URL(string: "https://raw.githubusercontent.com/jrmd/flit-plugins/main/")!
        let registryURL = baseURL.appendingPathComponent("registry.json")
        let manifestData = Data(#"{"id":"strict","name":"Strict","version":"1.0.0","permissions":["url:open","clipboard:read"]}"#.utf8)
        let validHash = PluginRegistryClient.computeBundleSHA256(files: ["plugin.json": manifestData])

        let fetcher = MockRegistryFetcher()
        let httpsFileURL = baseURL.appendingPathComponent("plugins/strict/plugin.json")
        fetcher.setResponse(manifestData, for: httpsFileURL)
        fetcher.setResponse(manifestData, for: URL(string: "http://example.com/plugin.json")!)
        fetcher.setResponse(manifestData, for: URL(string: "file:///tmp/plugin.json")!)

        let client = PluginRegistryClient(registryURL: registryURL, cacheURL: nil, fetcher: fetcher)

        // Reject http://
        let httpEntry = PluginRegistryEntry(
            id: "strict",
            name: "Strict",
            version: "1.0.0",
            permissions: ["url:open"],
            sha256: validHash,
            files: ["plugin.json": "http://example.com/plugin.json"]
        )
        await #expect(throws: PluginRegistryError.invalidRegistryURL("http://example.com/plugin.json")) {
            _ = try await client.downloadFiles(for: httpEntry, baseURL: baseURL)
        }

        // Reject file://
        let fileEntry = PluginRegistryEntry(
            id: "strict",
            name: "Strict",
            version: "1.0.0",
            permissions: ["url:open"],
            sha256: validHash,
            files: ["plugin.json": "file:///tmp/plugin.json"]
        )
        await #expect(throws: PluginRegistryError.invalidRegistryURL("file:///tmp/plugin.json")) {
            _ = try await client.downloadFiles(for: fileEntry, baseURL: baseURL)
        }

        // Reject empty sha256
        let noHashEntry = PluginRegistryEntry(
            id: "strict",
            name: "Strict",
            version: "1.0.0",
            permissions: ["url:open", "clipboard:read"],
            sha256: "",
            files: ["plugin.json": "plugins/strict/plugin.json"]
        )
        await #expect(throws: PluginRegistryError.self) {
            _ = try await client.downloadFiles(for: noHashEntry, baseURL: baseURL)
        }

        // Reject install when manifest declares permissions omitted from registry entry
        let tempDir = try makeTempDirectory(prefix: "flit-registry-escalate")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let manager = PluginManager(
            pluginsDirectory: tempDir.appendingPathComponent("Plugins", isDirectory: true),
            stateFileURL: tempDir.appendingPathComponent("plugins-state.json"),
            registry: ActionRegistry(),
            settingsStore: PluginSettingsStore(storageDirectory: tempDir, keychain: InMemoryKeychainStore()),
            cacheStore: PluginCacheStore(persistenceURL: nil),
            hostBridge: RecordingHostBridge()
        )
        let underReportedEntry = PluginRegistryEntry(
            id: "strict",
            name: "Strict",
            version: "1.0.0",
            permissions: ["url:open"],
            sha256: validHash,
            files: ["plugin.json": "plugins/strict/plugin.json"]
        )
        await #expect(throws: PluginRegistryError.self) {
            _ = try await client.install(entry: underReportedEntry, baseURL: baseURL, into: manager)
        }

        // checkForUpdates must stage pendingUpdate (not auto-update) if downloaded manifest expands permissions
        let v1 = Data(#"{"id":"strict","name":"Strict","version":"0.9.0","permissions":["url:open"]}"#.utf8)
        _ = try manager.installPlugin(
            id: "strict",
            files: ["plugin.json": v1],
            source: .marketplace(sha256: PluginRegistryClient.computeBundleSHA256(files: ["plugin.json": v1])),
            approvedPermissions: ["url:open"]
        )
        let updateIndex = PluginRegistryIndex(
            baseURL: baseURL.absoluteString,
            plugins: [underReportedEntry]
        )
        fetcher.setResponse(try JSONEncoder().encode(updateIndex), for: registryURL)
        let report = await client.checkForUpdates(manager: manager)
        #expect(report.autoUpdated.isEmpty)
        #expect(report.awaitingApproval == ["strict"])
        #expect(manager.record(for: "strict")?.pendingUpdate?.addedPermissions == ["clipboard:read"])
    }
}

// MARK: - 8. AppleShortcutsProvider Tests

@Suite("AppleShortcutsProvider")
struct AppleShortcutsProviderTests {
    @Test("Uses cached targetsSync, refreshes via targets(), and returns runner output")
    func shortcutsLifecycle() async throws {
        let runner = MockShortcutsRunner(shortcuts: ["Morning Routine", "Focus Mode"], runResult: "Focus enabled\nAll set")
        let provider = AppleShortcutsProvider(runner: runner, cacheTTL: 60)
        let action = provider.actions()[0]

        // Before initial refresh, targetsSync returns nil.
        #expect(provider.targetsSync(for: action, query: "") == nil)

        // First async targets() call populates the cache.
        let loaded = await provider.targets(for: action, query: "")
        #expect(loaded.map(\.title).contains("Morning Routine"))
        #expect(loaded.map(\.title).contains("Focus Mode"))

        // Cached targetsSync now serves ranked results immediately.
        let filtered = provider.targetsSync(for: action, query: "foc")
        #expect(filtered?.first?.title == "Focus Mode")

        // Execute runs the shortcut and formats stdout.
        let target = try #require(filtered?.first)
        let feedback = try await provider.execute(action: action, target: target)
        #expect(feedback.shouldDismiss == true)
        #expect(feedback.message.contains("Focus enabled"))
        #expect(runner.lastRun?.name == "Focus Mode")
    }
}

// MARK: - 9. LauncherViewModel Plugin UX Tests

@Suite("LauncherViewModel Plugin UX")
struct LauncherPluginUXTests {
    @Test("Breadcrumb push/pop via Tab/Return/Backspace/Escape")
    @MainActor
    func breadcrumbNavigation() async {
        let registry = ActionRegistry()
        let provider = MockLauncherPluginProvider()
        registry.register(provider)
        let vm = LauncherViewModel(registry: registry, actionMatchDelayNanoseconds: 0)

        vm.lockAction(MockLauncherPluginProvider.pluginAction)
        await vm.reloadTargetsNow()
        #expect(vm.breadcrumbStack.isEmpty)
        #expect(vm.targetMatches.first?.title == "Search Notes")

        // Tab pushes the breadcrumb step instead of locking into readyToRun.
        vm.handleTab()
        await vm.reloadTargetsNow()
        #expect(vm.breadcrumbStack.count == 1)
        #expect(vm.currentBreadcrumbStep?.stepID == "search-notes")
        #expect(vm.breadcrumbDisplayTitle == "Obsidian › Search Notes")
        #expect(vm.activeTargetUsesPreviewSplit == true)

        // Backspace on empty target pops the breadcrumb step back to root sub-actions.
        vm.targetQuery = ""
        vm.handleBackspaceOnEmptyTarget()
        #expect(vm.breadcrumbStack.isEmpty)
        #expect(vm.state == .targetFilter)

        // Return on a pushing plugin item also pushes the step; Escape pops it.
        await vm.reloadTargetsNow()
        await vm.handleReturn()
        #expect(vm.breadcrumbStack.count == 1)
        vm.handleEscape()
        #expect(vm.breadcrumbStack.isEmpty)
        #expect(vm.state == .targetFilter)
    }

    @Test("⌘K secondary actions toggle, navigate, and execute")
    @MainActor
    func secondaryActionsPopover() async {
        let registry = ActionRegistry()
        let provider = MockLauncherPluginProvider()
        registry.register(provider)
        let vm = LauncherViewModel(registry: registry, actionMatchDelayNanoseconds: 0)

        vm.lockAction(MockLauncherPluginProvider.pluginAction)
        await vm.reloadTargetsNow()
        vm.handleTab()
        await vm.reloadTargetsNow()

        #expect(vm.activeTargetSecondaryActions.count == 2)
        vm.toggleSecondaryActions()
        #expect(vm.isSecondaryActionsOpen == true)
        #expect(vm.secondaryActionIndex == 0)

        vm.moveSecondaryActionSelection(by: 1)
        #expect(vm.secondaryActionIndex == 1)

        let feedback = await vm.executeSelectedSecondaryAction()
        #expect(feedback?.message == "Ran Copy Path")
        #expect(provider.lastSecondary?.id == "copy")
        #expect(vm.isSecondaryActionsOpen == false)
    }

    @Test("activePluginForm opens, cancels via Escape, and submits form values")
    @MainActor
    func pluginFormFlow() async {
        let registry = ActionRegistry()
        let provider = MockLauncherPluginProvider()
        registry.register(provider)
        let vm = LauncherViewModel(registry: registry, actionMatchDelayNanoseconds: 0)

        vm.lockAction(MockLauncherPluginProvider.pluginAction)
        await vm.reloadTargetsNow()
        vm.moveSelectionDown() // Highlight "New Note" form item.
        vm.handleTab()
        #expect(vm.activePluginForm?.title == "New Note")

        // Escape cancels the active form without dismissing the whole launcher.
        vm.handleEscape()
        #expect(vm.activePluginForm == nil)
        #expect(vm.state == .targetFilter)

        // Re-open via Return and submit.
        await vm.handleReturn()
        #expect(vm.activePluginForm != nil)
        let feedback = await vm.submitPluginForm(values: ["title": "Architecture Notes"])
        #expect(feedback?.message == "Created Architecture Notes")
        #expect(provider.lastFormValues?["title"] == "Architecture Notes")
        #expect(vm.activePluginForm == nil)
    }

    @Test("activePluginDetail displays and dismisses on Escape")
    @MainActor
    func pluginDetailFlow() async {
        let registry = ActionRegistry()
        let provider = MockLauncherPluginProvider()
        registry.register(provider)
        let vm = LauncherViewModel(registry: registry, actionMatchDelayNanoseconds: 0)

        vm.lockAction(MockLauncherPluginProvider.detailAction)
        await vm.handleReturn()
        #expect(vm.activePluginDetail?.title == "Result Detail")
        #expect(vm.activeTargetSecondaryActions.count == 1)

        vm.handleEscape()
        #expect(vm.activePluginDetail == nil)
    }

    @Test("onRequestPluginSetup fires when execution returns requiresPluginSetupID")
    @MainActor
    func pluginSetupCallback() async {
        let registry = ActionRegistry()
        let provider = MockLauncherPluginProvider()
        registry.register(provider)
        let vm = LauncherViewModel(registry: registry, actionMatchDelayNanoseconds: 0)

        var requestedPluginID: String?
        vm.onRequestPluginSetup = { pluginID in
            requestedPluginID = pluginID
        }

        vm.lockAction(MockLauncherPluginProvider.setupAction)
        await vm.handleReturn()
        #expect(requestedPluginID == "mock-plugin")
    }

    @Test("PluginManifest decodes hiddenApps/suppressedApps and PluginManager syncs activeHiddenApps")
    @MainActor
    func pluginHiddenAppsManifestAndManagerSync() throws {
        let dir = try makeTempDirectory(prefix: "flit-hidden-plugins")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Decode hiddenApps, suppressedApps, explicit empty [], and omitted.
        let hiddenJSON = Data(#"{"id":"p1","name":"P1","version":"1.0.0","hiddenApps":["App One","com.example.one"]}"#.utf8)
        let suppressedJSON = Data(#"{"id":"p2","name":"P2","version":"1.0.0","suppressedApps":["App Two"]}"#.utf8)
        let explicitEmptyJSON = Data(#"{"id":"system-settings","name":"System Settings","version":"1.0.0","hiddenApps":[]}"#.utf8)
        let omittedJSON = Data(#"{"id":"system-settings","name":"System Settings","version":"1.0.0"}"#.utf8)

        let m1 = try JSONDecoder().decode(PluginManifest.self, from: hiddenJSON)
        #expect(m1.hasExplicitHiddenApps == true)
        #expect(m1.hiddenApps == ["App One", "com.example.one"])

        let m2 = try JSONDecoder().decode(PluginManifest.self, from: suppressedJSON)
        #expect(m2.hasExplicitHiddenApps == true)
        #expect(m2.hiddenApps == ["App Two"])

        let m3 = try JSONDecoder().decode(PluginManifest.self, from: explicitEmptyJSON)
        #expect(m3.hasExplicitHiddenApps == true)
        #expect(m3.hiddenApps.isEmpty)
        #expect(PluginManager.effectiveHiddenApps(for: m3).isEmpty)

        let m4 = try JSONDecoder().decode(PluginManifest.self, from: omittedJSON)
        #expect(m4.hasExplicitHiddenApps == false)
        #expect(PluginManager.effectiveHiddenApps(for: m4) == ["com.apple.systempreferences", "System Settings"])

        // PluginManager syncs hidden apps on load, toggle, disable, and uninstall.
        let registry = ActionRegistry()
        let settingsStore = PluginSettingsStore(storageDirectory: dir.appendingPathComponent("settings"))
        let cacheStore = PluginCacheStore(persistenceURL: nil)
        let manager = PluginManager(
            pluginsDirectory: dir.appendingPathComponent("Plugins"),
            registry: registry,
            settingsStore: settingsStore,
            cacheStore: cacheStore
        )

        var snapshots: [[String]] = []
        manager.onHiddenAppsChanged = { snapshots.append($0) }

        try manager.installPlugin(id: "system-settings", files: ["plugin.json": omittedJSON], source: .local, approvedPermissions: [])
        #expect(manager.activeHiddenApps == ["com.apple.systempreferences", "System Settings"])
        #expect(snapshots.last == ["com.apple.systempreferences", "System Settings"])

        manager.setHideAppsInFirstSearch(id: "system-settings", false)
        #expect(manager.activeHiddenApps.isEmpty)
        #expect(snapshots.last == [])

        manager.setHideAppsInFirstSearch(id: "system-settings", true)
        #expect(manager.activeHiddenApps == ["com.apple.systempreferences", "System Settings"])

        manager.setEnabled(id: "system-settings", false)
        #expect(manager.activeHiddenApps.isEmpty)

        manager.setEnabled(id: "system-settings", true)
        #expect(manager.activeHiddenApps == ["com.apple.systempreferences", "System Settings"])

        try manager.uninstallPlugin(id: "system-settings")
        #expect(manager.activeHiddenApps.isEmpty)
        #expect(snapshots.last == [])
    }
}
