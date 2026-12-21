import CryptoKit
import Foundation
import os

private let registryLogger = Logger(subsystem: "com.flit.launcher", category: "PluginRegistryClient")

// MARK: - Registry Models

public struct PluginRegistryEntry: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let version: String
    public let description: String
    public let author: String
    public let category: String
    public let icon: String
    public let permissions: [String]
    public let sha256: String
    /// Maps relative POSIX filename (e.g. `"plugin.json"`, `"main.js"`) to either
    /// an absolute download URL or a path relative to the registry base URL.
    public let files: [String: String]
    /// Short human-readable action summary titles.
    public let actions: [String]
    public let hasJS: Bool
    public let homepage: String?
    public let updatedAt: String?

    public init(
        id: String,
        name: String,
        version: String,
        description: String = "",
        author: String = "",
        category: String = "General",
        icon: String = "",
        permissions: [String] = [],
        sha256: String = "",
        files: [String: String] = [:],
        actions: [String] = [],
        hasJS: Bool = false,
        homepage: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.author = author
        self.category = category
        self.icon = icon
        self.permissions = permissions
        self.sha256 = sha256
        self.files = files
        self.actions = actions
        self.hasJS = hasJS
        self.homepage = homepage
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case version
        case description
        case author
        case category
        case icon
        case permissions
        case sha256
        case files
        case actions
        case hasJS
        case homepage
        case updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        version = try container.decode(String.self, forKey: .version)
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        author = try container.decodeIfPresent(String.self, forKey: .author) ?? ""
        category = try container.decodeIfPresent(String.self, forKey: .category) ?? "General"
        icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? ""
        permissions = try container.decodeIfPresent([String].self, forKey: .permissions) ?? []
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        files = try container.decodeIfPresent([String: String].self, forKey: .files) ?? [:]
        actions = try container.decodeIfPresent([String].self, forKey: .actions) ?? []
        hasJS = try container.decodeIfPresent(Bool.self, forKey: .hasJS) ?? false
        homepage = try container.decodeIfPresent(String.self, forKey: .homepage)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }
}

public struct PluginRegistryIndex: Codable, Sendable, Hashable {
    public let schemaVersion: Int
    public let generatedAt: String
    public let baseURL: String?
    public let plugins: [PluginRegistryEntry]

    public init(
        schemaVersion: Int = 1,
        generatedAt: String = "",
        baseURL: String? = nil,
        plugins: [PluginRegistryEntry]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.baseURL = baseURL
        self.plugins = plugins
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case generatedAt
        case baseURL
        case plugins
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        generatedAt = try container.decodeIfPresent(String.self, forKey: .generatedAt) ?? ""
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL)
        plugins = try container.decodeIfPresent([PluginRegistryEntry].self, forKey: .plugins) ?? []
    }
}

// MARK: - Fetching

public protocol PluginRegistryFetching: Sendable {
    func fetchData(from url: URL) async throws -> Data
}

public struct URLSessionRegistryFetcher: PluginRegistryFetching {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetchData(from url: URL) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            throw PluginRegistryError.downloadFailed("Failed to fetch \(url.absoluteString): \(error.localizedDescription)")
        }

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PluginRegistryError.downloadFailed("HTTP \(http.statusCode) while fetching \(url.absoluteString)")
        }

        return data
    }
}

// MARK: - Errors & Reports

public enum PluginRegistryError: Error, LocalizedError, Sendable, Equatable {
    case invalidRegistryURL(String)
    case checksumMismatch(pluginID: String, expected: String, actual: String)
    case pluginNotFound(String)
    case downloadFailed(String)
    case invalidInstallLink(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRegistryURL(let value):
            "Invalid plugin registry URL: \(value)"
        case .checksumMismatch(let pluginID, let expected, let actual):
            "Checksum mismatch for plugin '\(pluginID)': expected \(expected), got \(actual)"
        case .pluginNotFound(let pluginID):
            "Plugin '\(pluginID)' was not found in the registry"
        case .downloadFailed(let detail):
            "Plugin download failed: \(detail)"
        case .invalidInstallLink(let raw):
            "Invalid plugin install link: \(raw)"
        }
    }
}

public struct PluginUpdateReport: Sendable, Equatable {
    public var autoUpdated: [String]
    public var awaitingApproval: [String]
    public var upToDate: [String]
    public var failed: [String: String]

    public init(
        autoUpdated: [String] = [],
        awaitingApproval: [String] = [],
        upToDate: [String] = [],
        failed: [String: String] = [:]
    ) {
        self.autoUpdated = autoUpdated
        self.awaitingApproval = awaitingApproval
        self.upToDate = upToDate
        self.failed = failed
    }
}

// MARK: - Registry Client

public struct PluginRegistryClient: Sendable {
    public static let defaultRegistryURL = URL(string: "https://raw.githubusercontent.com/jrmd/flit-plugins/main/registry.json")!
    public static let pluginsRepositoryURL = URL(string: "https://github.com/jrmd/flit-plugins")!
    public static let appRepositoryURL = URL(string: "https://github.com/jrmd/flit")!
    private static let defaultCacheTTL: TimeInterval = 300

    public let registryURL: URL
    public let cacheURL: URL?
    private let fetcher: any PluginRegistryFetching

    public init(
        registryURL: URL = defaultRegistryURL,
        cacheURL: URL? = nil,
        fetcher: any PluginRegistryFetching = URLSessionRegistryFetcher()
    ) {
        self.registryURL = registryURL
        self.cacheURL = cacheURL
        self.fetcher = fetcher
    }

    // MARK: - Index Fetching

    public func fetchIndex(forceRefresh: Bool = false) async throws -> PluginRegistryIndex {
        if !forceRefresh, let fresh = loadCachedIndex(maxAge: Self.defaultCacheTTL) {
            return fresh
        }

        do {
            let data = try await fetcher.fetchData(from: registryURL)
            let index = try JSONDecoder().decode(PluginRegistryIndex.self, from: data)
            persistCache(data)
            return index
        } catch {
            if let cached = loadCachedIndex(maxAge: nil) {
                registryLogger.warning("Using cached plugin registry after fetch error: \(error.localizedDescription, privacy: .public)")
                return cached
            }
            throw error
        }
    }

    // MARK: - Downloading & Verification

    public func downloadFiles(for entry: PluginRegistryEntry, baseURL: URL? = nil) async throws -> [String: Data] {
        guard !entry.files.isEmpty else {
            throw PluginRegistryError.downloadFailed("Plugin '\(entry.id)' has no files listed in registry")
        }

        let effectiveBase = Self.ensureTrailingSlash(baseURL ?? registryURL.deletingLastPathComponent())
        let sortedFilenames = entry.files.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var downloaded: [String: Data] = [:]

        for filename in sortedFilenames {
            guard Self.isSafeRelativeFilename(filename) else {
                throw PluginRegistryError.downloadFailed("Unsafe relative filename '\(filename)' in plugin '\(entry.id)'")
            }
            guard let rawTarget = entry.files[filename] else { continue }
            let targetURL = try Self.resolveFileURL(rawTarget, relativeTo: effectiveBase)
            let data = try await fetcher.fetchData(from: targetURL)
            downloaded[filename] = data
        }

        let expected = entry.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard expected.count == 64, expected.allSatisfy(\.isHexDigit) else {
            throw PluginRegistryError.downloadFailed("Plugin '\(entry.id)' is missing a valid SHA-256 checksum")
        }

        let actual = Self.computeBundleSHA256(files: downloaded)
        guard actual == expected else {
            throw PluginRegistryError.checksumMismatch(
                pluginID: entry.id,
                expected: expected,
                actual: actual
            )
        }

        return downloaded
    }

    /// Deterministic bundle SHA-256 matching `PluginsCatalog/scripts/build-registry.mjs`:
    /// for each filename sorted ascending by UTF-8 codepoint order, updates a single
    /// SHA-256 hasher with `filename + "\0"` UTF-8 bytes followed by the raw file bytes.
    public static func computeBundleSHA256(files: [String: Data]) -> String {
        var hasher = SHA256()
        let sortedFilenames = files.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        let nullByte = Data([0])

        for filename in sortedFilenames {
            hasher.update(data: Data(filename.utf8))
            hasher.update(data: nullByte)
            if let content = files[filename] {
                hasher.update(data: content)
            }
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Installation & Updates

    @MainActor
    public func install(
        entry: PluginRegistryEntry,
        baseURL: URL? = nil,
        into manager: PluginManager
    ) async throws -> InstalledPluginRecord {
        let files = try await downloadFiles(for: entry, baseURL: baseURL)
        guard let manifestData = files["plugin.json"],
              let manifest = try? JSONDecoder().decode(PluginManifest.self, from: manifestData) else {
            throw PluginRegistryError.downloadFailed("Plugin '\(entry.id)' is missing a valid plugin.json manifest")
        }

        let declaredPermissions = Set(manifest.permissions)
        let registryPermissions = Set(entry.permissions)
        guard declaredPermissions.isSubset(of: registryPermissions) else {
            throw PluginRegistryError.downloadFailed(
                "Plugin '\(entry.id)' manifest requests permissions not listed in registry entry"
            )
        }

        let verifiedSHA = entry.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return try manager.installPlugin(
            id: entry.id,
            files: files,
            source: .marketplace(sha256: verifiedSHA),
            approvedPermissions: entry.permissions
        )
    }

    @MainActor
    public func checkForUpdates(manager: PluginManager) async -> PluginUpdateReport {
        var report = PluginUpdateReport()

        let index: PluginRegistryIndex
        do {
            index = try await fetchIndex(forceRefresh: true)
        } catch {
            report.failed["_registry"] = error.localizedDescription
            return report
        }

        let indexBaseURL: URL?
        if let rawBase = index.baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !rawBase.isEmpty {
            indexBaseURL = URL(string: rawBase)
        } else {
            indexBaseURL = nil
        }

        let entriesByID = Dictionary(
            index.plugins.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for record in manager.installedPlugins {
            guard case .marketplace = record.source else { continue }
            guard let entry = entriesByID[record.id] else { continue }

            guard Self.isNewerVersion(entry.version, than: record.manifest.version) else {
                report.upToDate.append(record.id)
                continue
            }

            do {
                let files = try await downloadFiles(for: entry, baseURL: indexBaseURL)
                guard let manifestData = files["plugin.json"],
                      let downloadedManifest = try? JSONDecoder().decode(PluginManifest.self, from: manifestData) else {
                    throw PluginRegistryError.downloadFailed(
                        "Plugin '\(entry.id)' update is missing a valid plugin.json manifest"
                    )
                }

                let verifiedSHA = entry.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let requestedPermissions = Set(entry.permissions).union(downloadedManifest.permissions)
                let addedPermissions = requestedPermissions
                    .subtracting(record.approvedPermissions)
                    .sorted()

                if addedPermissions.isEmpty {
                    _ = try manager.installPlugin(
                        id: entry.id,
                        files: files,
                        source: .marketplace(sha256: verifiedSHA),
                        approvedPermissions: entry.permissions
                    )
                    report.autoUpdated.append(record.id)
                } else {
                    var encodedFiles: [String: String] = [:]
                    encodedFiles.reserveCapacity(files.count)
                    for (filename, data) in files {
                        guard let text = String(data: data, encoding: .utf8) else {
                            throw PluginRegistryError.downloadFailed(
                                "File '\(filename)' in update for '\(entry.id)' is not valid UTF-8"
                            )
                        }
                        encodedFiles[filename] = text
                    }

                    let pending = PluginPendingUpdate(
                        version: entry.version,
                        addedPermissions: addedPermissions,
                        sha256: verifiedSHA,
                        files: encodedFiles
                    )
                    manager.setPendingUpdate(id: record.id, pending)
                    report.awaitingApproval.append(record.id)
                }
            } catch {
                report.failed[record.id] = error.localizedDescription
            }
        }

        return report
    }

    // MARK: - Deep Links & SemVer

    /// Parses `flit://install?id=<plugin-id>`, validating that the plugin ID
    /// is non-empty and contains only ASCII lowercase letters, digits, and hyphens (`[a-z0-9-]`).
    public static func parseInstallDeepLink(_ url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        guard components.scheme?.lowercased() == "flit",
              components.host?.lowercased() == "install" else {
            return nil
        }
        guard components.path.isEmpty || components.path == "/" else {
            return nil
        }
        guard let queryItems = components.queryItems else {
            return nil
        }

        let idItems = queryItems.filter { $0.name == "id" }
        guard idItems.count == 1, let rawID = idItems[0].value, isValidPluginID(rawID) else {
            return nil
        }
        return rawID
    }

    /// Returns `true` when `candidate` represents a strictly newer semantic version than `current`.
    public static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        guard let lhs = ParsedSemVer.parse(candidate),
              let rhs = ParsedSemVer.parse(current) else {
            return false
        }
        return lhs > rhs
    }

    // MARK: - Helpers

    private static func isValidPluginID(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        for byte in id.utf8 {
            let isLower = (byte >= 0x61 && byte <= 0x7A) // 'a'...'z'
            let isDigit = (byte >= 0x30 && byte <= 0x39) // '0'...'9'
            let isHyphen = (byte == 0x2D)                // '-'
            if !(isLower || isDigit || isHyphen) {
                return false
            }
        }
        return true
    }

    private static func isSafeRelativeFilename(_ name: String) -> Bool {
        guard !name.isEmpty,
              !name.hasPrefix("/"),
              !name.hasPrefix("\\"),
              !name.contains("\0"),
              !name.contains("\\") else {
            return false
        }
        let segments = name.split(separator: "/", omittingEmptySubsequences: false)
        return segments.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func ensureTrailingSlash(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return url
        }
        if !components.path.hasSuffix("/") {
            components.path += "/"
        }
        return components.url ?? url
    }

    private static func resolveFileURL(_ rawTarget: String, relativeTo baseURL: URL) throws -> URL {
        let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PluginRegistryError.invalidRegistryURL(rawTarget)
        }

        if let parsed = URL(string: trimmed), let scheme = parsed.scheme?.lowercased() {
            guard scheme == "https", parsed.host != nil else {
                throw PluginRegistryError.invalidRegistryURL(rawTarget)
            }
            return parsed
        }

        let normalizedPath = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
        guard let resolved = URL(string: normalizedPath, relativeTo: baseURL)?.absoluteURL else {
            throw PluginRegistryError.invalidRegistryURL(rawTarget)
        }
        guard resolved.scheme?.lowercased() == "https", resolved.host != nil else {
            throw PluginRegistryError.invalidRegistryURL(resolved.absoluteString)
        }
        return resolved
    }

    private func loadCachedIndex(maxAge: TimeInterval?) -> PluginRegistryIndex? {
        guard let cacheURL else { return nil }
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: cacheURL.path) else { return nil }

        if let maxAge,
           let attrs = try? fileManager.attributesOfItem(atPath: cacheURL.path),
           let modified = attrs[.modificationDate] as? Date,
           Date.now.timeIntervalSince(modified) > maxAge {
            return nil
        }

        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        return try? JSONDecoder().decode(PluginRegistryIndex.self, from: data)
    }

    private func persistCache(_ data: Data) {
        guard let cacheURL else { return }
        do {
            let parent = cacheURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try data.write(to: cacheURL, options: .atomic)
        } catch {
            registryLogger.warning("Failed to write registry cache to \(cacheURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - SemVer Parsing

private struct ParsedSemVer: Comparable {
    let core: [Int]
    let prerelease: [String]

    static func parse(_ raw: String) -> ParsedSemVer? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }

        // Strip build metadata (+...)
        if let plusIndex = text.firstIndex(of: "+") {
            text = String(text[..<plusIndex])
        }

        let coreString: String
        let prereleaseParts: [String]
        if let dashIndex = text.firstIndex(of: "-") {
            coreString = String(text[..<dashIndex])
            let pre = String(text[text.index(after: dashIndex)...])
            prereleaseParts = pre.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            if prereleaseParts.contains(where: \.isEmpty) { return nil }
        } else {
            coreString = text
            prereleaseParts = []
        }

        let coreSegments = coreString.split(separator: ".", omittingEmptySubsequences: false)
        guard !coreSegments.isEmpty else { return nil }

        var numbers: [Int] = []
        numbers.reserveCapacity(coreSegments.count)
        for seg in coreSegments {
            guard !seg.isEmpty, let value = Int(seg), value >= 0 else {
                return nil
            }
            numbers.append(value)
        }

        return ParsedSemVer(core: numbers, prerelease: prereleaseParts)
    }

    static func < (lhs: ParsedSemVer, rhs: ParsedSemVer) -> Bool {
        let count = max(lhs.core.count, rhs.core.count)
        for idx in 0..<count {
            let l = idx < lhs.core.count ? lhs.core[idx] : 0
            let r = idx < rhs.core.count ? rhs.core[idx] : 0
            if l != r { return l < r }
        }

        switch (lhs.prerelease.isEmpty, rhs.prerelease.isEmpty) {
        case (true, true):
            return false
        case (true, false):
            return false // Release > prerelease
        case (false, true):
            return true  // Prerelease < release
        case (false, false):
            let minCount = min(lhs.prerelease.count, rhs.prerelease.count)
            for idx in 0..<minCount {
                let l = lhs.prerelease[idx]
                let r = rhs.prerelease[idx]
                if l == r { continue }

                let lNum = Int(l)
                let rNum = Int(r)
                switch (lNum, rNum) {
                case let (ln?, rn?):
                    return ln < rn
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return l.utf8.lexicographicallyPrecedes(r.utf8)
                }
            }
            return lhs.prerelease.count < rhs.prerelease.count
        }
    }
}
