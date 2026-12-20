import Foundation

/// Single usage record tracked by `FrecencyStore`.
public struct FrecencyEntry: Sendable, Codable, Equatable {
    public var count: Int
    public var lastUsedAt: Date

    public init(count: Int, lastUsedAt: Date) {
        self.count = count
        self.lastUsedAt = lastUsedAt
    }
}

/// Protocol abstracting frecency scoring so tests and executors can swap implementations cleanly.
public protocol FrecencyTracking: Sendable {
    func record(key: String, at date: Date) async
    func score(for key: String, at date: Date) async -> Double
    func allScores(at date: Date) async -> [String: Double]
}

/// Lightweight JSON-persisted frecency tracker stored at
/// `~/Library/Application Support/Flit/frecency.json`.
public actor FrecencyStore: FrecencyTracking {
    public static let defaultHalfLifeSeconds: TimeInterval = 7 * 24 * 60 * 60 // 7 days
    public static let defaultMaxScore: Double = 160.0

    public nonisolated let fileURL: URL
    public nonisolated let halfLifeSeconds: TimeInterval

    private var entries: [String: FrecencyEntry] = [:]
    private var isLoaded = false
    private let autoSave: Bool

    /// Returns the default persistence file URL:
    /// `~/Library/Application Support/Flit/frecency.json`.
    public static func defaultFileURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("Flit", isDirectory: true)
            .appendingPathComponent("frecency.json", isDirectory: false)
    }

    public static func actionKey(_ actionID: String) -> String {
        "action:\(actionID)"
    }

    public static func targetKey(actionID: String, targetID: String) -> String {
        "target:\(actionID):\(targetID)"
    }

    public init(
        fileURL: URL = FrecencyStore.defaultFileURL(),
        halfLifeSeconds: TimeInterval = FrecencyStore.defaultHalfLifeSeconds,
        autoSave: Bool = true
    ) {
        self.fileURL = fileURL
        self.halfLifeSeconds = max(60, halfLifeSeconds)
        self.autoSave = autoSave
    }

    /// Loads entries from disk (idempotent unless `force` is true).
    public func load(force: Bool = false) {
        guard !isLoaded || force else { return }
        isLoaded = true
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            entries = [:]
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            entries = try decoder.decode([String: FrecencyEntry].self, from: data)
        } catch {
            entries = [:]
        }
    }

    public func record(key: String, at date: Date = .now) {
        load()
        if var existing = entries[key] {
            existing.count += 1
            existing.lastUsedAt = max(existing.lastUsedAt, date)
            entries[key] = existing
        } else {
            entries[key] = FrecencyEntry(count: 1, lastUsedAt: date)
        }
        if autoSave {
            flush()
        }
    }

    public func score(for key: String, at date: Date = .now) -> Double {
        load()
        guard let entry = entries[key] else { return 0 }
        return computeScore(entry: entry, now: date)
    }

    public func allScores(at date: Date = .now) -> [String: Double] {
        load()
        var result: [String: Double] = [:]
        result.reserveCapacity(entries.count)
        for (key, entry) in entries {
            result[key] = computeScore(entry: entry, now: date)
        }
        return result
    }

    public func entry(for key: String) -> FrecencyEntry? {
        load()
        return entries[key]
    }

    /// Writes current entries atomically to `fileURL`.
    public func flush() {
        let dir = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(entries)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Non-fatal: launcher remains fully usable even if disk write fails.
        }
    }

    /// Clears all in-memory entries and removes the persisted file if present.
    public func reset() {
        entries = [:]
        isLoaded = true
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func computeScore(entry: FrecencyEntry, now: Date) -> Double {
        let age = max(0, now.timeIntervalSince(entry.lastUsedAt))
        let decay = pow(0.5, age / halfLifeSeconds)
        // Logarithmic frequency growth prevents a single heavily-used item from drowning out strong query matches.
        let frequencyWeight = log2(Double(max(1, entry.count)) + 1.0) * 28.0
        let recencyBonus = decay * 18.0
        return min(Self.defaultMaxScore, frequencyWeight * decay + recencyBonus)
    }
}
