import Foundation
import os

/// Thread-safe TTL JSON cache for plugins, optionally persisted to disk.
public final class PluginCacheStore: Sendable {
    private struct CacheEntry: Codable, Sendable {
        var valueJSON: String
        var expiresAt: Date?
    }

    public static var defaultURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Flit", isDirectory: true)
            .appendingPathComponent("plugin-cache.json", isDirectory: false)
    }

    public let persistenceURL: URL?
    private let storage: OSAllocatedUnfairLock<[String: [String: CacheEntry]]>

    public init(persistenceURL: URL? = PluginCacheStore.defaultURL) {
        self.persistenceURL = persistenceURL
        let initial = persistenceURL.map(Self.loadFromDisk) ?? [:]
        self.storage = OSAllocatedUnfairLock(initialState: initial)
    }

    public func get(pluginID: String, key: String, now: Date = .now) -> String? {
        storage.withLock { dict in
            guard let entry = dict[pluginID]?[key] else {
                return nil
            }
            if let expiresAt = entry.expiresAt, expiresAt <= now {
                Self.removeEntry(pluginID: pluginID, key: key, from: &dict)
                if let persistenceURL {
                    try? Self.saveToDisk(dict, fileURL: persistenceURL)
                }
                return nil
            }
            return entry.valueJSON
        }
    }

    public func set(
        pluginID: String,
        key: String,
        valueJSON: String,
        ttlSeconds: TimeInterval? = nil,
        now: Date = .now
    ) {
        storage.withLock { dict in
            if let ttlSeconds, ttlSeconds <= 0 {
                let removed = Self.removeEntry(pluginID: pluginID, key: key, from: &dict)
                if removed, let persistenceURL {
                    try? Self.saveToDisk(dict, fileURL: persistenceURL)
                }
                return
            }

            let expiresAt = ttlSeconds.map { now.addingTimeInterval($0) }
            var bucket = dict[pluginID] ?? [:]
            bucket[key] = CacheEntry(valueJSON: valueJSON, expiresAt: expiresAt)
            dict[pluginID] = bucket
            if let persistenceURL {
                try? Self.saveToDisk(dict, fileURL: persistenceURL)
            }
        }
    }

    public func delete(pluginID: String, key: String) {
        storage.withLock { dict in
            guard Self.removeEntry(pluginID: pluginID, key: key, from: &dict) else { return }
            if let persistenceURL {
                try? Self.saveToDisk(dict, fileURL: persistenceURL)
            }
        }
    }

    public func clear(pluginID: String) {
        storage.withLock { dict in
            guard dict.removeValue(forKey: pluginID) != nil else { return }
            if let persistenceURL {
                try? Self.saveToDisk(dict, fileURL: persistenceURL)
            }
        }
    }

    @discardableResult
    private static func removeEntry(
        pluginID: String,
        key: String,
        from dict: inout [String: [String: CacheEntry]]
    ) -> Bool {
        guard var bucket = dict[pluginID], bucket.removeValue(forKey: key) != nil else {
            return false
        }
        if bucket.isEmpty {
            dict.removeValue(forKey: pluginID)
        } else {
            dict[pluginID] = bucket
        }
        return true
    }

    private static func loadFromDisk(fileURL: URL) -> [String: [String: CacheEntry]] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return [:]
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try JSONDecoder().decode([String: [String: CacheEntry]].self, from: data)
        } catch {
            return [:]
        }
    }

    private static func saveToDisk(_ dict: [String: [String: CacheEntry]], fileURL: URL) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(dict)
        try data.write(to: fileURL, options: [.atomic])
    }
}
