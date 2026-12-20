import Foundation
import os
import Security

/// Errors thrown by `SystemKeychainStore` when a Security.framework call fails.
public enum PluginKeychainError: Error, LocalizedError, Sendable, Equatable {
    case encodingFailed
    case osStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "Failed to encode secret value as UTF-8."
        case .osStatus(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "Keychain operation failed: \(message)"
        }
    }
}

/// Abstraction over secret storage so tests can substitute an in-memory store.
public protocol PluginKeychainStoring: Sendable {
    func readSecret(service: String, account: String) -> String?
    func writeSecret(_ value: String, service: String, account: String) throws
    func deleteSecret(service: String, account: String) throws
}

/// Production Keychain-backed secret store using macOS `Security.framework`.
public struct SystemKeychainStore: PluginKeychainStoring, Sendable {
    public init() {}

    public func readSecret(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func writeSecret(_ value: String, service: String, account: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw PluginKeychainError.encodingFailed
        }

        let lookupQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(lookupQuery as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus == errSecItemNotFound {
            var addQuery = lookupQuery
            addQuery[kSecValueData as String] = data
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw PluginKeychainError.osStatus(addStatus)
            }
            return
        }

        throw PluginKeychainError.osStatus(updateStatus)
    }

    public func deleteSecret(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw PluginKeychainError.osStatus(status)
        }
    }
}

/// Thread-safe in-memory Keychain double for unit tests and previews.
public final class InMemoryKeychainStore: PluginKeychainStoring, Sendable {
    private struct Key: Hashable, Sendable {
        let service: String
        let account: String
    }

    private let secrets: OSAllocatedUnfairLock<[Key: String]>

    public init() {
        self.secrets = OSAllocatedUnfairLock(initialState: [:])
    }

    public func readSecret(service: String, account: String) -> String? {
        let key = Key(service: service, account: account)
        return secrets.withLock { $0[key] }
    }

    public func writeSecret(_ value: String, service: String, account: String) throws {
        let key = Key(service: service, account: account)
        secrets.withLock { $0[key] = value }
    }

    public func deleteSecret(service: String, account: String) throws {
        let key = Key(service: service, account: account)
        secrets.withLock { _ = $0.removeValue(forKey: key) }
    }
}

/// Persists non-secret plugin settings as JSON (`plugin-settings.json`) and
/// stores `.secret` settings exclusively in the Keychain.
public final class PluginSettingsStore: Sendable {
    public static let keychainServicePrefix = "com.flit.launcher.plugin."

    public let fileURL: URL
    private let keychain: any PluginKeychainStoring
    private let storage: OSAllocatedUnfairLock<[String: [String: String]]>

    public static func defaultStorageDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Flit", isDirectory: true)
    }

    public static func keychainService(for pluginID: String) -> String {
        "\(keychainServicePrefix)\(pluginID)"
    }

    public init(
        storageDirectory: URL? = nil,
        keychain: any PluginKeychainStoring = SystemKeychainStore()
    ) {
        let directory = storageDirectory ?? Self.defaultStorageDirectory()
        self.fileURL = directory.appendingPathComponent("plugin-settings.json", isDirectory: false)
        self.keychain = keychain
        let initial = Self.loadFromDisk(fileURL: self.fileURL)
        self.storage = OSAllocatedUnfairLock(initialState: initial)
    }

    public func value(forKey key: String, pluginID: String, schema: PluginSettingSchema? = nil) -> String? {
        if schema?.type == .secret {
            let service = Self.keychainService(for: pluginID)
            if let secret = keychain.readSecret(service: service, account: key), !secret.isEmpty {
                return secret
            }
            if let fallback = schema?.defaultValue, !fallback.isEmpty {
                return fallback
            }
            return nil
        }

        let stored = storage.withLock { $0[pluginID]?[key] }
        if let stored, !stored.isEmpty {
            return stored
        }
        if let fallback = schema?.defaultValue, !fallback.isEmpty {
            return fallback
        }
        return nil
    }

    public func setValue(_ value: String?, forKey key: String, pluginID: String, isSecret: Bool = false) throws {
        if isSecret {
            let service = Self.keychainService(for: pluginID)
            if let value, !value.isEmpty {
                try keychain.writeSecret(value, service: service, account: key)
            } else {
                try keychain.deleteSecret(service: service, account: key)
            }

            // Guarantee secret keys never remain persisted in the JSON file.
            try storage.withLock { dict in
                guard var pluginSettings = dict[pluginID], pluginSettings.removeValue(forKey: key) != nil else {
                    return
                }
                if pluginSettings.isEmpty {
                    dict.removeValue(forKey: pluginID)
                } else {
                    dict[pluginID] = pluginSettings
                }
                try Self.saveToDisk(dict, fileURL: fileURL)
            }
            return
        }

        try storage.withLock { dict in
            var pluginSettings = dict[pluginID] ?? [:]
            if let value, !value.isEmpty {
                pluginSettings[key] = value
                dict[pluginID] = pluginSettings
            } else {
                pluginSettings.removeValue(forKey: key)
                if pluginSettings.isEmpty {
                    dict.removeValue(forKey: pluginID)
                } else {
                    dict[pluginID] = pluginSettings
                }
            }
            try Self.saveToDisk(dict, fileURL: fileURL)
        }
    }

    /// Merges schema defaults, persisted non-secret JSON values, and Keychain secrets.
    /// Secret values are returned strictly in-memory for plugin execution and never written to JSON.
    public func allValues(for manifest: PluginManifest) -> [String: String] {
        var resolved: [String: String] = [:]
        var secretKeys = Set<String>()

        for setting in manifest.settings {
            if let defaultValue = setting.defaultValue, !defaultValue.isEmpty {
                resolved[setting.key] = defaultValue
            }
            if setting.type == .secret {
                secretKeys.insert(setting.key)
            }
        }

        let persisted = storage.withLock { $0[manifest.id] ?? [:] }
        for (key, value) in persisted where !secretKeys.contains(key) && !value.isEmpty {
            resolved[key] = value
        }

        let service = Self.keychainService(for: manifest.id)
        for key in secretKeys {
            if let secret = keychain.readSecret(service: service, account: key), !secret.isEmpty {
                resolved[key] = secret
            }
        }

        return resolved
    }

    public func missingRequiredSettings(for manifest: PluginManifest) -> [PluginSettingSchema] {
        manifest.settings.filter { setting in
            guard setting.required else { return false }
            let current = value(forKey: setting.key, pluginID: manifest.id, schema: setting)
            guard let current else { return true }
            return current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public func deleteAll(for pluginID: String, secretKeys: [String] = []) {
        let service = Self.keychainService(for: pluginID)
        for key in secretKeys {
            try? keychain.deleteSecret(service: service, account: key)
        }

        storage.withLock { dict in
            guard dict.removeValue(forKey: pluginID) != nil else { return }
            try? Self.saveToDisk(dict, fileURL: fileURL)
        }
    }

    public func isConfigured(manifest: PluginManifest) -> Bool {
        missingRequiredSettings(for: manifest).isEmpty
    }

    private static func loadFromDisk(fileURL: URL) -> [String: [String: String]] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return [:]
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try JSONDecoder().decode([String: [String: String]].self, from: data)
        } catch {
            return [:]
        }
    }

    private static func saveToDisk(_ dict: [String: [String: String]], fileURL: URL) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(dict)
        try data.write(to: fileURL, options: [.atomic])
    }
}
