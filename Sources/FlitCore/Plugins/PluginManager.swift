import Foundation
import Observation
import os

/// Errors thrown by `PluginManager` during installation, validation, updates, or removal.
public enum PluginManagerError: Error, LocalizedError, Sendable, Equatable {
    case invalidPluginID(String)
    case unsafeFilePath(String)
    case missingManifest(pluginID: String)
    case manifestIDMismatch(expected: String, actual: String)
    case pluginNotFound(String)
    case noPendingUpdate(String)
    case invalidEntryPath(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPluginID(let id):
            "Invalid plugin ID: '\(id)'"
        case .unsafeFilePath(let path):
            "Unsafe relative file path in plugin bundle: '\(path)'"
        case .missingManifest(let pluginID):
            "Plugin '\(pluginID)' is missing plugin.json"
        case .manifestIDMismatch(let expected, let actual):
            "Plugin manifest ID '\(actual)' does not match target ID '\(expected)'"
        case .pluginNotFound(let id):
            "Plugin '\(id)' is not installed"
        case .noPendingUpdate(let id):
            "Plugin '\(id)' has no pending update"
        case .invalidEntryPath(let entry):
            "Invalid plugin entry script path: '\(entry)'"
        }
    }
}

/// Manages installed Flit plugins on disk, persisted metadata (`plugins-state.json`),
/// hot-reload directory watching, and registration in `ActionRegistry`.
@MainActor
@Observable
public final class PluginManager {
    private struct PersistedPluginState: Codable, Sendable {
        var isEnabled: Bool
        var source: PluginInstallSource
        var approvedPermissions: [String]
        var localExecApproved: Bool
        var pendingUpdate: PluginPendingUpdate?
        var hideAppsInFirstSearch: Bool = true

        init(
            isEnabled: Bool,
            source: PluginInstallSource,
            approvedPermissions: [String],
            localExecApproved: Bool,
            pendingUpdate: PluginPendingUpdate?,
            hideAppsInFirstSearch: Bool = true
        ) {
            self.isEnabled = isEnabled
            self.source = source
            self.approvedPermissions = approvedPermissions
            self.localExecApproved = localExecApproved
            self.pendingUpdate = pendingUpdate
            self.hideAppsInFirstSearch = hideAppsInFirstSearch
        }

        private enum CodingKeys: String, CodingKey {
            case isEnabled, source, approvedPermissions, localExecApproved, pendingUpdate, hideAppsInFirstSearch
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
            self.source = try container.decode(PluginInstallSource.self, forKey: .source)
            self.approvedPermissions = try container.decode([String].self, forKey: .approvedPermissions)
            self.localExecApproved = try container.decode(Bool.self, forKey: .localExecApproved)
            self.pendingUpdate = try container.decodeIfPresent(PluginPendingUpdate.self, forKey: .pendingUpdate)
            self.hideAppsInFirstSearch = try container.decodeIfPresent(Bool.self, forKey: .hideAppsInFirstSearch) ?? true
        }
    }

    /// Built-in default hidden-app rules for legacy marketplace plugins whose `plugin.json`
    /// predates the `hiddenApps` manifest field. Explicit `"hiddenApps"` (including `[]`) overrides this.
    public static let defaultHiddenAppsByPluginID: [String: [String]] = [
        "system-settings": ["com.apple.systempreferences", "System Settings"]
    ]

    /// Returns the effective app identifiers/names a plugin asks to hide from stage-1 search.
    public static func effectiveHiddenApps(for manifest: PluginManifest) -> [String] {
        if manifest.hasExplicitHiddenApps {
            return manifest.hiddenApps
        }
        return defaultHiddenAppsByPluginID[manifest.id] ?? []
    }

    /// Owns `DispatchSource` handles and their debounce task outside main-actor isolation
    /// so `deinit` can cleanly cancel all file descriptors.
    private final class DirectoryWatcher: @unchecked Sendable {
        private let lock = NSLock()
        private let queue = DispatchQueue(label: "com.flit.launcher.plugin-watcher", qos: .utility)
        private var sources: [DispatchSourceFileSystemObject] = []
        private var debounceWorkItem: DispatchWorkItem?

        func replaceWatchedURLs(_ urls: [URL], debounceInterval: TimeInterval = 0.15, onChange: @escaping @Sendable () -> Void) {
            let uniquePaths = Array(Set(urls.map(\.path))).sorted()
            var newSources: [DispatchSourceFileSystemObject] = []
            newSources.reserveCapacity(uniquePaths.count)

            for path in uniquePaths {
                let fd = open(path, O_EVTONLY)
                guard fd >= 0 else { continue }

                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd,
                    eventMask: [.write, .delete, .rename, .extend, .attrib],
                    queue: queue
                )
                source.setEventHandler { [weak self] in
                    self?.scheduleDebounced(interval: debounceInterval, onChange: onChange)
                }
                source.setCancelHandler {
                    close(fd)
                }
                source.resume()
                newSources.append(source)
            }

            lock.lock()
            let oldSources = sources
            sources = newSources
            lock.unlock()

            for old in oldSources {
                old.cancel()
            }
        }

        func stop() {
            lock.lock()
            let oldSources = sources
            let pendingWork = debounceWorkItem
            sources = []
            debounceWorkItem = nil
            lock.unlock()

            pendingWork?.cancel()
            for source in oldSources {
                source.cancel()
            }
        }

        private func scheduleDebounced(interval: TimeInterval, onChange: @escaping @Sendable () -> Void) {
            let workItem = DispatchWorkItem {
                onChange()
            }
            lock.lock()
            let previous = debounceWorkItem
            debounceWorkItem = workItem
            lock.unlock()

            previous?.cancel()
            queue.asyncAfter(deadline: .now() + interval, execute: workItem)
        }

        deinit {
            stop()
        }
    }

    public static var defaultPluginsDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Flit", isDirectory: true)
            .appendingPathComponent("Plugins", isDirectory: true)
    }

    public let pluginsDirectory: URL
    public let stateFileURL: URL

    public private(set) var installedPlugins: [InstalledPluginRecord] = []
    public private(set) var lastError: String?

    /// Invoked whenever the effective list of plugin-hidden L1 app identifiers/names changes.
    public var onHiddenAppsChanged: (([String]) -> Void)?

    /// Deduplicated list of app identifiers/names currently hidden from stage-1 search by enabled plugins.
    public var activeHiddenApps: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for record in installedPlugins where record.isEnabled && record.hideAppsInFirstSearch {
            for rule in Self.effectiveHiddenApps(for: record.manifest) {
                let normalized = rule.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
                result.append(rule.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        return result
    }

    private let registry: ActionRegistry
    private let settingsStore: PluginSettingsStore
    private let cacheStore: PluginCacheStore
    private let hostBridge: any PluginHostBridge

    private var persistedState: [String: PersistedPluginState] = [:]
    private var providersByID: [String: PluginActionProvider] = [:]
    private var runtimesByID: [String: JavaScriptPluginRuntime] = [:]
    private var isWatching: Bool = false
    private let watcher = DirectoryWatcher()
    private let logger = Logger(subsystem: "com.flit.launcher", category: "PluginManager")

    public init(
        pluginsDirectory: URL = PluginManager.defaultPluginsDirectory,
        stateFileURL: URL? = nil,
        registry: ActionRegistry,
        settingsStore: PluginSettingsStore,
        cacheStore: PluginCacheStore,
        hostBridge: any PluginHostBridge = DefaultPluginHostBridge()
    ) {
        self.pluginsDirectory = pluginsDirectory
        self.stateFileURL = stateFileURL
            ?? pluginsDirectory
                .deletingLastPathComponent()
                .appendingPathComponent("plugins-state.json", isDirectory: false)
        self.registry = registry
        self.settingsStore = settingsStore
        self.cacheStore = cacheStore
        self.hostBridge = hostBridge
        self.persistedState = Self.loadState(from: self.stateFileURL)
    }

    // MARK: - Loading & Reloading

    public func loadAll() {
        lastError = nil
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)

        persistedState = Self.loadState(from: stateFileURL)

        // Remove any previously registered plugin providers before scanning fresh.
        for pluginID in providersByID.keys {
            registry.unregister(providerID: PluginActionProvider.providerID(for: pluginID))
        }
        providersByID.removeAll()
        runtimesByID.removeAll()

        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: pluginsDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ).sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            lastError = "Failed to scan plugins directory: \(error.localizedDescription)"
            installedPlugins = []
            refreshWatchersIfActive()
            return
        }

        var loadedRecords: [InstalledPluginRecord] = []
        var errors: [String] = []

        for folderURL in entries {
            let isDir = (try? folderURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }

            let manifestURL = folderURL.appendingPathComponent("plugin.json", isDirectory: false)
            guard fileManager.fileExists(atPath: manifestURL.path) else { continue }

            do {
                let record = try loadRecord(from: folderURL)
                let provider = try buildProvider(for: record)
                loadedRecords.append(record)
                providersByID[record.id] = provider
                if let runtime = provider.runtime {
                    runtimesByID[record.id] = runtime
                }
                if record.isEnabled {
                    registry.register(provider)
                }
            } catch {
                let message = "Failed to load plugin at '\(folderURL.lastPathComponent)': \(error.localizedDescription)"
                logger.error("\(message, privacy: .public)")
                errors.append(message)
            }
        }

        loadedRecords.sort { lhs, rhs in
            let order = lhs.manifest.name.localizedCaseInsensitiveCompare(rhs.manifest.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id < rhs.id
        }

        installedPlugins = loadedRecords
        lastError = errors.isEmpty ? nil : errors.joined(separator: "\n")
        notifyHiddenAppsChanged()
        refreshWatchersIfActive()
    }

    public func reloadPlugin(id: String) {
        guard Self.isSafePluginID(id) else {
            lastError = PluginManagerError.invalidPluginID(id).localizedDescription
            return
        }

        let folderURL = directoryURL(for: id)
        let manifestURL = folderURL.appendingPathComponent("plugin.json", isDirectory: false)

        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            registry.unregister(providerID: PluginActionProvider.providerID(for: id))
            providersByID.removeValue(forKey: id)
            runtimesByID.removeValue(forKey: id)
            installedPlugins.removeAll { $0.id == id }
            notifyHiddenAppsChanged()
            refreshWatchersIfActive()
            return
        }

        do {
            let record = try loadRecord(from: folderURL)
            let provider = try buildProvider(for: record)

            providersByID[record.id] = provider
            if let runtime = provider.runtime {
                runtimesByID[record.id] = runtime
            } else {
                runtimesByID.removeValue(forKey: record.id)
            }

            upsertRecord(record)

            if record.isEnabled {
                registry.register(provider)
            } else {
                registry.unregister(providerID: PluginActionProvider.providerID(for: record.id))
            }

            lastError = nil
        } catch {
            registry.unregister(providerID: PluginActionProvider.providerID(for: id))
            providersByID.removeValue(forKey: id)
            runtimesByID.removeValue(forKey: id)
            installedPlugins.removeAll { $0.id == id }
            let message = "Failed to reload plugin '\(id)': \(error.localizedDescription)"
            logger.error("\(message, privacy: .public)")
            lastError = message
        }

        notifyHiddenAppsChanged()
        refreshWatchersIfActive()
    }

    // MARK: - Watching & Hot-Reload

    public func startWatching() {
        try? FileManager.default.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)
        isWatching = true
        refreshWatchersIfActive()
    }

    public func stopWatching() {
        isWatching = false
        watcher.stop()
    }

    private func refreshWatchersIfActive() {
        guard isWatching else { return }

        var urls: [URL] = [pluginsDirectory]
        let fileManager = FileManager.default
        if let entries = try? fileManager.contentsOfDirectory(
            at: pluginsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for folderURL in entries {
                let isDir = (try? folderURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                urls.append(folderURL)

                let manifestURL = folderURL.appendingPathComponent("plugin.json", isDirectory: false)
                if fileManager.fileExists(atPath: manifestURL.path) {
                    urls.append(manifestURL)
                    if let data = try? Data(contentsOf: manifestURL),
                       let manifest = try? JSONDecoder().decode(PluginManifest.self, from: data),
                       let entry = manifest.entry,
                       Self.isSafeRelativePath(entry) {
                        let entryURL = folderURL.appendingPathComponent(entry, isDirectory: false)
                        if fileManager.fileExists(atPath: entryURL.path) {
                            urls.append(entryURL)
                        }
                    }
                }
            }
        }

        watcher.replaceWatchedURLs(urls, debounceInterval: 0.15) { [weak self] in
            Task { @MainActor [weak self] in
                self?.loadAll()
            }
        }
    }

    // MARK: - Install / Uninstall

    @discardableResult
    public func installPlugin(
        id: String,
        files: [String: Data],
        source: PluginInstallSource,
        approvedPermissions: [String]
    ) throws -> InstalledPluginRecord {
        guard Self.isSafePluginID(id) else {
            throw PluginManagerError.invalidPluginID(id)
        }

        guard let manifestData = files["plugin.json"] else {
            throw PluginManagerError.missingManifest(pluginID: id)
        }

        // Validate every relative path before touching the filesystem.
        for filename in files.keys {
            guard Self.isSafeRelativePath(filename) else {
                throw PluginManagerError.unsafeFilePath(filename)
            }
        }

        let manifest = try JSONDecoder().decode(PluginManifest.self, from: manifestData)
        guard manifest.id == id else {
            throw PluginManagerError.manifestIDMismatch(expected: id, actual: manifest.id)
        }

        if let entry = manifest.entry, !Self.isSafeRelativePath(entry) {
            throw PluginManagerError.invalidEntryPath(entry)
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)

        let pluginDir = directoryURL(for: id).standardizedFileURL
        let rootPath = pluginDir.path.hasSuffix("/") ? pluginDir.path : pluginDir.path + "/"

        // Stage writes inside a temporary sibling folder before replacing the plugin directory.
        let stagingDir = pluginsDirectory.appendingPathComponent(".staging-\(id)-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer {
            if fileManager.fileExists(atPath: stagingDir.path) {
                try? fileManager.removeItem(at: stagingDir)
            }
        }

        let stagingRootPath = stagingDir.standardizedFileURL.path.hasSuffix("/")
            ? stagingDir.standardizedFileURL.path
            : stagingDir.standardizedFileURL.path + "/"

        for (relativePath, data) in files {
            let candidateURL = pluginDir.appendingPathComponent(relativePath).standardizedFileURL
            guard candidateURL.path.hasPrefix(rootPath) else {
                throw PluginManagerError.unsafeFilePath(relativePath)
            }

            let stagedURL = stagingDir.appendingPathComponent(relativePath).standardizedFileURL
            guard stagedURL.path.hasPrefix(stagingRootPath) else {
                throw PluginManagerError.unsafeFilePath(relativePath)
            }

            let parentDir = stagedURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
            try data.write(to: stagedURL, options: [.atomic])
        }

        if fileManager.fileExists(atPath: pluginDir.path) {
            _ = try fileManager.replaceItemAt(pluginDir, withItemAt: stagingDir)
        } else {
            try fileManager.moveItem(at: stagingDir, to: pluginDir)
        }

        let existing = persistedState[id]
        let isLocal: Bool = {
            if case .local = source { return true }
            return false
        }()

        persistedState[id] = PersistedPluginState(
            isEnabled: existing?.isEnabled ?? true,
            source: source,
            approvedPermissions: approvedPermissions,
            localExecApproved: isLocal ? (existing?.localExecApproved ?? false) : false,
            pendingUpdate: nil,
            hideAppsInFirstSearch: existing?.hideAppsInFirstSearch ?? true
        )
        saveState()

        reloadPlugin(id: id)

        guard let installed = record(for: id) else {
            throw PluginManagerError.pluginNotFound(id)
        }
        return installed
    }

    public func uninstallPlugin(id: String) throws {
        guard Self.isSafePluginID(id) else {
            throw PluginManagerError.invalidPluginID(id)
        }

        let secretKeys = record(for: id)?.manifest.settings
            .filter { $0.type == .secret }
            .map(\.key) ?? []

        registry.unregister(providerID: PluginActionProvider.providerID(for: id))
        providersByID.removeValue(forKey: id)
        runtimesByID.removeValue(forKey: id)
        installedPlugins.removeAll { $0.id == id }

        let pluginDir = directoryURL(for: id)
        if FileManager.default.fileExists(atPath: pluginDir.path) {
            try FileManager.default.removeItem(at: pluginDir)
        }

        settingsStore.deleteAll(for: id, secretKeys: secretKeys)
        cacheStore.clear(pluginID: id)

        persistedState.removeValue(forKey: id)
        saveState()
        notifyHiddenAppsChanged()
        refreshWatchersIfActive()
    }

    // MARK: - State Mutation

    public func setEnabled(id: String, _ enabled: Bool) {
        guard let index = installedPlugins.firstIndex(where: { $0.id == id }) else { return }
        var updated = installedPlugins[index]
        updated.isEnabled = enabled
        installedPlugins[index] = updated

        updatePersistedState(from: updated)
        saveState()

        if enabled {
            if let provider = providersByID[id] {
                registry.register(provider)
            } else {
                reloadPlugin(id: id)
                return
            }
        } else {
            registry.unregister(providerID: PluginActionProvider.providerID(for: id))
        }
        notifyHiddenAppsChanged()
    }

    public func setHideAppsInFirstSearch(id: String, _ hidden: Bool) {
        guard let index = installedPlugins.firstIndex(where: { $0.id == id }) else { return }
        var updated = installedPlugins[index]
        updated.hideAppsInFirstSearch = hidden
        installedPlugins[index] = updated

        updatePersistedState(from: updated)
        saveState()
        notifyHiddenAppsChanged()
    }

    public func setLocalExecApproved(id: String, _ approved: Bool) {
        guard let index = installedPlugins.firstIndex(where: { $0.id == id }) else { return }
        var updated = installedPlugins[index]
        guard case .local = updated.source else { return }

        updated.localExecApproved = approved
        installedPlugins[index] = updated

        updatePersistedState(from: updated)
        saveState()

        // Rebuild provider and JS runtime immediately so CapabilityGuard reflects the new flag.
        reloadPlugin(id: id)
    }

    public func setPendingUpdate(id: String, _ update: PluginPendingUpdate?) {
        guard let index = installedPlugins.firstIndex(where: { $0.id == id }) else { return }
        var updated = installedPlugins[index]
        updated.pendingUpdate = update
        installedPlugins[index] = updated

        updatePersistedState(from: updated)
        saveState()
    }

    public func approvePendingUpdate(id: String) throws {
        guard let current = record(for: id) else {
            throw PluginManagerError.pluginNotFound(id)
        }
        guard let pending = current.pendingUpdate else {
            throw PluginManagerError.noPendingUpdate(id)
        }

        var fileData: [String: Data] = [:]
        fileData.reserveCapacity(pending.files.count)
        for (filename, text) in pending.files {
            fileData[filename] = Data(text.utf8)
        }

        let mergedPermissions = Array(
            Set(current.approvedPermissions).union(pending.addedPermissions)
        ).sorted()

        _ = try installPlugin(
            id: id,
            files: fileData,
            source: .marketplace(sha256: pending.sha256),
            approvedPermissions: mergedPermissions
        )
    }

    public func record(for id: String) -> InstalledPluginRecord? {
        installedPlugins.first { $0.id == id }
    }

    // MARK: - Helpers

    private func directoryURL(for id: String) -> URL {
        pluginsDirectory.appendingPathComponent(id, isDirectory: true)
    }

    private func loadRecord(from folderURL: URL) throws -> InstalledPluginRecord {
        let manifestURL = folderURL.appendingPathComponent("plugin.json", isDirectory: false)
        let data = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: data)

        guard Self.isSafePluginID(manifest.id) else {
            throw PluginManagerError.invalidPluginID(manifest.id)
        }
        let folderName = folderURL.lastPathComponent
        guard manifest.id == folderName else {
            throw PluginManagerError.manifestIDMismatch(expected: folderName, actual: manifest.id)
        }

        let state = persistedState[manifest.id]
        let source = state?.source ?? .local
        let isLocal: Bool = {
            if case .local = source { return true }
            return false
        }()

        // Persisted approvedPermissions are authoritative once recorded; newly discovered
        // local plugins default to manifest permissions (with `localExecApproved` still false).
        let approvedPermissions = state?.approvedPermissions ?? manifest.permissions

        return InstalledPluginRecord(
            id: manifest.id,
            manifest: manifest,
            directoryURL: folderURL,
            source: source,
            isEnabled: state?.isEnabled ?? true,
            localExecApproved: isLocal ? (state?.localExecApproved ?? false) : false,
            approvedPermissions: approvedPermissions,
            pendingUpdate: state?.pendingUpdate,
            hideAppsInFirstSearch: state?.hideAppsInFirstSearch ?? true
        )
    }

    private func buildProvider(for record: InstalledPluginRecord) throws -> PluginActionProvider {
        let protectedPaths = PluginCapabilityGuard.defaultProtectedWritePaths + [pluginsDirectory, stateFileURL]
        let runtime: JavaScriptPluginRuntime?
        if let entry = record.manifest.entry, !entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard Self.isSafeRelativePath(entry) else {
                throw PluginManagerError.invalidEntryPath(entry)
            }
            let entryURL = record.directoryURL.appendingPathComponent(entry, isDirectory: false).standardizedFileURL
            let rootPath = record.directoryURL.standardizedFileURL.path.hasSuffix("/")
                ? record.directoryURL.standardizedFileURL.path
                : record.directoryURL.standardizedFileURL.path + "/"
            guard entryURL.path.hasPrefix(rootPath) else {
                throw PluginManagerError.invalidEntryPath(entry)
            }
            let scriptSource = try String(contentsOf: entryURL, encoding: .utf8)
            runtime = JavaScriptPluginRuntime(
                record: record,
                scriptSource: scriptSource,
                settingsStore: settingsStore,
                cacheStore: cacheStore,
                hostBridge: hostBridge,
                protectedWritePaths: protectedPaths
            )
        } else {
            runtime = nil
        }

        return PluginActionProvider(
            record: record,
            runtime: runtime,
            settingsStore: settingsStore,
            cacheStore: cacheStore,
            hostBridge: hostBridge,
            protectedWritePaths: protectedPaths
        )
    }

    private func upsertRecord(_ record: InstalledPluginRecord) {
        if let index = installedPlugins.firstIndex(where: { $0.id == record.id }) {
            installedPlugins[index] = record
        } else {
            installedPlugins.append(record)
        }
        installedPlugins.sort { lhs, rhs in
            let order = lhs.manifest.name.localizedCaseInsensitiveCompare(rhs.manifest.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    private func updatePersistedState(from record: InstalledPluginRecord) {
        persistedState[record.id] = PersistedPluginState(
            isEnabled: record.isEnabled,
            source: record.source,
            approvedPermissions: record.approvedPermissions,
            localExecApproved: record.localExecApproved,
            pendingUpdate: record.pendingUpdate,
            hideAppsInFirstSearch: record.hideAppsInFirstSearch
        )
    }

    private func notifyHiddenAppsChanged() {
        onHiddenAppsChanged?(activeHiddenApps)
    }

    private func saveState() {
        do {
            let parent = stateFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(persistedState)
            try data.write(to: stateFileURL, options: [.atomic])
        } catch {
            logger.error("Failed to persist plugins-state.json: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func loadState(from fileURL: URL) -> [String: PersistedPluginState] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return [:]
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try JSONDecoder().decode([String: PersistedPluginState].self, from: data)
        } catch {
            return [:]
        }
    }

    // MARK: - Path Safety Validation

    private static func isSafePluginID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128 else { return false }
        guard id != ".", id != "..", !id.contains("/") , !id.contains("\\"), !id.contains("\0") else {
            return false
        }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 97 && scalar.value <= 122) || // a-z
            (scalar.value >= 65 && scalar.value <= 90) ||  // A-Z
            (scalar.value >= 48 && scalar.value <= 57) ||  // 0-9
            scalar == "-" || scalar == "_" || scalar == "."
        }
    }

    private static func isSafeRelativePath(_ rawPath: String) -> Bool {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed == rawPath,
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("~"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0") else {
            return false
        }

        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        for part in parts {
            if part.isEmpty || part == "." || part == ".." {
                return false
            }
        }
        return true
    }
}
