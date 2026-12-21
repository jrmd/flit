import Foundation

/// Errors thrown when a plugin attempts an operation outside its declared or approved capabilities.
public enum PluginCapabilityError: Error, LocalizedError, Sendable, Equatable {
    case permissionDenied(pluginID: String, capability: String, detail: String)
    case invalidPath(String)
    case invalidURL(String)
    case localExecNotApproved(pluginID: String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied(let pluginID, let capability, let detail):
            return "Plugin '\(pluginID)' denied capability '\(capability)': \(detail)"
        case .invalidPath(let path):
            return "Invalid path: '\(path)'"
        case .invalidURL(let urlString):
            return "Invalid or disallowed URL: '\(urlString)'"
        case .localExecNotApproved(let pluginID):
            return "Plugin '\(pluginID)' is not approved to execute local commands."
        }
    }
}

/// Enforces manifest-declared permissions, scoped filesystem containment, domain allowlists,
/// and local-only command execution rules for a plugin instance.
public struct PluginCapabilityGuard: Sendable {
    public let pluginID: String
    public let rawPermissions: [String]
    public let parsedPermissions: [PluginPermission]
    public let source: PluginInstallSource
    public let localExecApproved: Bool
    public let settings: [String: String]
    public let protectedWritePaths: [URL]

    public static var defaultProtectedWritePaths: [URL] {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return [appSupport.appendingPathComponent("Flit", isDirectory: true)]
    }

    private static let allowedURLOpenSchemes: Set<String> = [
        "http", "https", "mailto", "tel", "sms", "maps", "facetime", "shortcuts",
        "x-apple.systempreferences", "x-apple-reminderkit", "itms-apps", "macappstore",
        "calshow", "ical", "notes", "message", "feed",
        "obsidian", "vscode", "vscode-insiders", "cursor", "notion", "slack", "linear",
        "figma", "bear", "things", "todoist", "ulysses", "raycast", "spotify", "discord",
        "zoommtg", "drafts", "craftdocs", "logseq", "arc"
    ]

    private static let loopbackHosts: Set<String> = [
        "localhost", "127.0.0.1", "::1", "[::1]"
    ]

    private static let maxSymlinkHops = 40

    public init(
        pluginID: String,
        rawPermissions: [String],
        source: PluginInstallSource,
        localExecApproved: Bool,
        settings: [String: String],
        protectedWritePaths: [URL] = PluginCapabilityGuard.defaultProtectedWritePaths
    ) {
        self.pluginID = pluginID
        self.rawPermissions = rawPermissions
        self.parsedPermissions = rawPermissions.compactMap { PluginPermission.parse($0) }
        self.source = source
        self.localExecApproved = localExecApproved
        self.settings = settings
        self.protectedWritePaths = protectedWritePaths
    }

    public static func isAllowedURLOpenURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
            return false
        }
        return allowedURLOpenSchemes.contains(scheme)
    }

    public func checkURLOpen(_ url: URL) throws {
        guard parsedPermissions.contains(.urlOpen) else {
            throw PluginCapabilityError.permissionDenied(
                pluginID: pluginID,
                capability: "url:open",
                detail: "Permission 'url:open' is not declared."
            )
        }
        guard Self.isAllowedURLOpenURL(url) else {
            throw PluginCapabilityError.invalidURL(url.absoluteString)
        }
    }

    public func checkFileOpen(_ path: String) throws {
        let canonical = try canonicalizePath(path)

        if parsedPermissions.contains(.fileOpen) {
            return
        }

        let allowedScopes = fsReadScopes() + fsWriteScopes()
        if allowedScopes.contains(where: { isPath(canonical, containedIn: $0) }) {
            return
        }

        throw PluginCapabilityError.permissionDenied(
            pluginID: pluginID,
            capability: "file:open",
            detail: "Requires 'file:open' or a matching 'fs:read'/'fs:write' scope for '\(path)'."
        )
    }

    public func checkFetch(url: URL) throws {
        guard let scheme = url.scheme?.lowercased(),
              let rawHost = url.host?.lowercased(),
              !rawHost.isEmpty else {
            throw PluginCapabilityError.invalidURL(url.absoluteString)
        }

        let isLoopback = Self.loopbackHosts.contains(rawHost)
        guard scheme == "https" || (scheme == "http" && isLoopback) else {
            throw PluginCapabilityError.invalidURL(url.absoluteString)
        }

        let allowedPatterns = parsedPermissions.compactMap { permission -> String? in
            if case .fetch(let domain) = permission {
                let normalized = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return normalized.isEmpty ? nil : normalized
            }
            return nil
        }

        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard allowedPatterns.contains(where: { Self.host(host, matchesPattern: $0) }) else {
            throw PluginCapabilityError.permissionDenied(
                pluginID: pluginID,
                capability: "fetch:\(rawHost)",
                detail: "Host '\(rawHost)' is not allowed by declared fetch permissions."
            )
        }
    }

    public func checkFSRead(path: String) throws -> URL {
        let canonical = try canonicalizePath(path)
        let allowedScopes = fsReadScopes()
        guard allowedScopes.contains(where: { isPath(canonical, containedIn: $0) }) else {
            throw PluginCapabilityError.permissionDenied(
                pluginID: pluginID,
                capability: "fs:read",
                detail: "Path '\(path)' is outside all allowed 'fs:read' scopes."
            )
        }
        return canonical
    }

    public func checkImagePreviewPath(_ path: String, pluginDirectory: URL? = nil) throws -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            throw PluginCapabilityError.invalidPath(path)
        }

        let candidateInput: String
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            candidateInput = trimmed
        } else if let pluginDirectory {
            candidateInput = pluginDirectory.appendingPathComponent(trimmed).path
        } else {
            throw PluginCapabilityError.invalidPath(path)
        }

        let canonical = try canonicalizePath(candidateInput)

        if let pluginDirectory,
           let canonicalPluginDir = try? canonicalizePath(pluginDirectory.path),
           isPath(canonical, containedIn: canonicalPluginDir) {
            return canonical
        }

        let allowedScopes = fsReadScopes()
        guard allowedScopes.contains(where: { isPath(canonical, containedIn: $0) }) else {
            throw PluginCapabilityError.permissionDenied(
                pluginID: pluginID,
                capability: "fs:read",
                detail: "Image preview path '\(path)' is outside the plugin directory and all allowed 'fs:read' scopes."
            )
        }
        return canonical
    }

    public func checkFSWrite(path: String) throws -> URL {
        let canonical = try canonicalizePath(path)
        let allowedScopes = fsWriteScopes()
        guard allowedScopes.contains(where: { isPath(canonical, containedIn: $0) }) else {
            throw PluginCapabilityError.permissionDenied(
                pluginID: pluginID,
                capability: "fs:write",
                detail: "Path '\(path)' is outside all allowed 'fs:write' scopes."
            )
        }
        for protectedURL in protectedWritePaths {
            if let canonicalProtected = try? canonicalizePath(protectedURL.path),
               isPath(canonical, containedIn: canonicalProtected) {
                throw PluginCapabilityError.permissionDenied(
                    pluginID: pluginID,
                    capability: "fs:write",
                    detail: "Path '\(path)' is inside a protected Flit directory."
                )
            }
        }
        return canonical
    }

    public func checkClipboardRead() throws {
        guard parsedPermissions.contains(.clipboardRead) else {
            throw PluginCapabilityError.permissionDenied(
                pluginID: pluginID,
                capability: "clipboard:read",
                detail: "Permission 'clipboard:read' is not declared."
            )
        }
    }

    public func checkClipboardWrite() throws {
        guard parsedPermissions.contains(.clipboardWrite) else {
            throw PluginCapabilityError.permissionDenied(
                pluginID: pluginID,
                capability: "clipboard:write",
                detail: "Permission 'clipboard:write' is not declared."
            )
        }
    }

    public func checkPaste() throws {
        guard parsedPermissions.contains(.paste) else {
            throw PluginCapabilityError.permissionDenied(
                pluginID: pluginID,
                capability: "paste",
                detail: "Permission 'paste' is not declared."
            )
        }
    }

    public func checkExecLocal() throws {
        guard source == .local, localExecApproved, parsedPermissions.contains(.execLocal) else {
            throw PluginCapabilityError.localExecNotApproved(pluginID: pluginID)
        }
    }

    // MARK: - Helpers

    private func fsReadScopes() -> [URL] {
        parsedPermissions.compactMap { permission in
            guard case .fsRead(let scope) = permission else { return nil }
            return resolveScope(scope)
        }
    }

    private func fsWriteScopes() -> [URL] {
        parsedPermissions.compactMap { permission in
            guard case .fsWrite(let scope) = permission else { return nil }
            return resolveScope(scope)
        }
    }

    private func resolveScope(_ rawScope: String) -> URL? {
        let trimmed = rawScope.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }

        let substituted: String
        if trimmed.hasPrefix("$") {
            let afterDollar = trimmed.dropFirst()
            let keyEnd = afterDollar.firstIndex(of: "/") ?? afterDollar.endIndex
            let settingKey = String(afterDollar[..<keyEnd])
            guard !settingKey.isEmpty,
                  let resolvedValue = settings[settingKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !resolvedValue.isEmpty else {
                return nil
            }
            let remainder = String(afterDollar[keyEnd...])
            substituted = resolvedValue + remainder
        } else {
            substituted = trimmed
        }

        return try? canonicalizePath(substituted)
    }

    /// Canonicalizes an absolute or `~`-prefixed path while resolving symlinks
    /// component-by-component so `..` after a symlink cannot escape containment.
    private func canonicalizePath(_ rawPath: String) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            throw PluginCapabilityError.invalidPath(rawPath)
        }

        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw PluginCapabilityError.invalidPath(rawPath)
        }

        let fileManager = FileManager.default
        var remaining = expanded.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var resolvedSegments: [String] = []
        var symlinkHops = 0

        while !remaining.isEmpty {
            let segment = remaining.removeFirst()
            if segment == "." {
                continue
            }
            if segment == ".." {
                if !resolvedSegments.isEmpty {
                    resolvedSegments.removeLast()
                }
                continue
            }

            resolvedSegments.append(segment)
            let candidatePath = "/" + resolvedSegments.joined(separator: "/")

            guard let attributes = try? fileManager.attributesOfItem(atPath: candidatePath),
                  let fileType = attributes[.type] as? FileAttributeType,
                  fileType == .typeSymbolicLink else {
                continue
            }

            symlinkHops += 1
            guard symlinkHops <= Self.maxSymlinkHops else {
                throw PluginCapabilityError.invalidPath(rawPath)
            }

            let destination = try fileManager.destinationOfSymbolicLink(atPath: candidatePath)
            let destinationSegments = destination.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            if destination.hasPrefix("/") {
                resolvedSegments.removeAll(keepingCapacity: true)
            } else {
                resolvedSegments.removeLast()
            }
            remaining.insert(contentsOf: destinationSegments, at: 0)
        }

        let combinedPath = resolvedSegments.isEmpty ? "/" : "/" + resolvedSegments.joined(separator: "/")
        return URL(fileURLWithPath: combinedPath)
    }

    private func isPath(_ candidate: URL, containedIn root: URL) -> Bool {
        let normalizedRoot = Self.normalizedPathString(root.path)
        let normalizedCandidate = Self.normalizedPathString(candidate.path)
        if normalizedRoot == "/" {
            return normalizedCandidate.hasPrefix("/")
        }
        return normalizedCandidate == normalizedRoot || normalizedCandidate.hasPrefix(normalizedRoot + "/")
    }

    private static func normalizedPathString(_ path: String) -> String {
        guard path.count > 1, path.hasSuffix("/") else { return path }
        return String(path.dropLast())
    }

    private static func host(_ host: String, matchesPattern pattern: String) -> Bool {
        if pattern == "*" {
            return true
        }
        if pattern.hasPrefix("*.") {
            let suffix = String(pattern.dropFirst()) // keeps leading "."
            return host.hasSuffix(suffix) && host.count > suffix.count
        }
        return host == pattern
    }
}
