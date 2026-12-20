@preconcurrency import AppKit
import CryptoKit
import Foundation
import os

/// Thread-safe clipboard history store and background `NSPasteboard.general` monitor
/// conforming to `ActionProvider`.
///
/// Captures plain text, URLs, file URLs, hex colors, and images (PNG files under
/// `<storageDirectory>/images/<id>.png`). Deduplicates existing matches while preserving
/// pinned state, persists metadata to `<storageDirectory>/history.json`, and enforces a
/// configurable maximum count of unpinned entries.
public final class ClipboardStore: ActionProvider, Sendable {
    public static let actionID = "clipboard"
    public static let defaultMaxUnpinnedItems = 200
    public static let defaultPollIntervalNanoseconds: UInt64 = 400_000_000
    public static let selfWrittenPasteboardType = NSPasteboard.PasteboardType("com.flit.launcher.self-write")

    private struct IndexedClipboardEntry: Sendable {
        let baseTarget: TargetItem
        let titleEntry: PreparedSearchEntry
        let aliasEntries: [PreparedSearchEntry]
        let subtitleEntry: PreparedSearchEntry?
    }

    private struct Storage: Sendable {
        var items: [ClipboardItemPayload] = []
        var indexedByID: [String: IndexedClipboardEntry] = [:]
        var imageHashes: [String: String] = [:]
        var lastChangeCount: Int?
        var loaded: Bool = false
        var monitorTask: Task<Void, Never>?
        var isMonitoring: Bool = false
    }

    public let id: String = "ClipboardStore"
    public let storageDirectory: URL
    public let historyFileURL: URL
    public let imagesDirectoryURL: URL
    public let maxUnpinnedItems: Int
    public let pollIntervalNanoseconds: UInt64
    public let autoSave: Bool
    private let onChange: (@Sendable () -> Void)?

    private let storage: OSAllocatedUnfairLock<Storage>

    public static func defaultStorageDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Flit", isDirectory: true)
            .appendingPathComponent("clipboard", isDirectory: true)
    }

    public init(
        storageDirectory: URL = ClipboardStore.defaultStorageDirectory(),
        maxUnpinnedItems: Int = ClipboardStore.defaultMaxUnpinnedItems,
        pollIntervalNanoseconds: UInt64 = ClipboardStore.defaultPollIntervalNanoseconds,
        autoSave: Bool = true,
        onChange: (@Sendable () -> Void)? = nil
    ) {
        self.storageDirectory = storageDirectory
        self.historyFileURL = storageDirectory.appendingPathComponent("history.json", isDirectory: false)
        self.imagesDirectoryURL = storageDirectory.appendingPathComponent("images", isDirectory: true)
        self.maxUnpinnedItems = max(1, maxUnpinnedItems)
        self.pollIntervalNanoseconds = max(50_000_000, pollIntervalNanoseconds)
        self.autoSave = autoSave
        self.onChange = onChange
        self.storage = OSAllocatedUnfairLock(initialState: Storage())

        load(force: false)
    }

    deinit {
        let task = storage.withLock { state -> Task<Void, Never>? in
            state.isMonitoring = false
            let existing = state.monitorTask
            state.monitorTask = nil
            return existing
        }
        task?.cancel()
    }

    // MARK: - Pasteboard Monitoring

    public var isMonitoring: Bool {
        storage.withLock { $0.isMonitoring }
    }

    /// Begins polling `NSPasteboard.general.changeCount` in the background (default 0.4s).
    /// Safe to call repeatedly; subsequent calls while already monitoring are no-ops.
    public func startMonitoring() {
        let shouldStart = storage.withLock { state -> Bool in
            if state.isMonitoring { return false }
            state.isMonitoring = true
            return true
        }
        guard shouldStart else { return }

        let interval = pollIntervalNanoseconds
        let task = Task { [weak self] in
            // Seed with the current pasteboard changeCount so launch doesn't spuriously
            // duplicate stale content if history already exists, while capturing if empty.
            if let self {
                await MainActor.run {
                    let isEmpty = self.storage.withLock { $0.items.isEmpty }
                    let currentCount = NSPasteboard.general.changeCount
                    if isEmpty {
                        _ = self.captureCurrentPasteboard(ignoreChangeCount: true)
                    } else {
                        self.storage.withLock { $0.lastChangeCount = currentCount }
                    }
                }
            }

            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: interval)
                } catch {
                    break
                }
                guard let self, !Task.isCancelled else { break }
                await MainActor.run {
                    _ = self.captureCurrentPasteboard(ignoreChangeCount: false)
                }
            }
        }

        storage.withLock { state in
            if state.isMonitoring {
                state.monitorTask = task
            } else {
                task.cancel()
            }
        }
    }

    /// Stops background pasteboard polling cleanly.
    public func stopMonitoring() {
        let task = storage.withLock { state -> Task<Void, Never>? in
            state.isMonitoring = false
            let existing = state.monitorTask
            state.monitorTask = nil
            return existing
        }
        task?.cancel()
    }

    /// Inspects `NSPasteboard.general` and records any new supported content.
    /// Skips entries carrying `Self.selfWrittenPasteboardType`.
    @MainActor
    @discardableResult
    public func captureCurrentPasteboard(ignoreChangeCount: Bool = false) -> ClipboardItemPayload? {
        let pasteboard = NSPasteboard.general
        let currentCount = pasteboard.changeCount

        let previousCount = storage.withLock { $0.lastChangeCount }
        if !ignoreChangeCount, previousCount == currentCount {
            return nil
        }
        storage.withLock { $0.lastChangeCount = currentCount }

        // Avoid re-capturing content written by Flit itself.
        if let types = pasteboard.types, types.contains(Self.selfWrittenPasteboardType) {
            return nil
        }

        let frontmost = NSWorkspace.shared.frontmostApplication
        let appName = frontmost?.localizedName
        let bundleID = frontmost?.bundleIdentifier

        // 1. File URLs first (Finder puts file URL + filename text + icon TIFF on pasteboard).
        let readOptions: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: readOptions) as? [URL],
           !urls.isEmpty {
            return captureFileURLs(urls, sourceAppName: appName, sourceBundleID: bundleID)
        }

        // 2. Explicit URL type (excluding file:// which should already be handled above).
        if let urlString = pasteboard.string(forType: .URL)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !urlString.isEmpty,
           let url = URL(string: urlString),
           let scheme = url.scheme?.lowercased() {
            if scheme == "file" {
                return captureFileURLs([url], sourceAppName: appName, sourceBundleID: bundleID)
            }
            if scheme == "http" || scheme == "https" {
                return captureURL(url, sourceAppName: appName, sourceBundleID: bundleID)
            }
        }

        // 3. Plain text (prefer text over accompanying rich bitmap previews from browsers/editors).
        if let text = pasteboard.string(forType: .string) {
            return captureText(text, sourceAppName: appName, sourceBundleID: bundleID)
        }

        // 4. Images (PNG preferred, then TIFF/NSImage converted to PNG).
        if let pngData = pasteboard.data(forType: .png), !pngData.isEmpty {
            let dimensions = Self.imagePixelSize(from: pngData)
            return captureImage(
                pngData: pngData,
                pixelWidth: dimensions?.width,
                pixelHeight: dimensions?.height,
                sourceAppName: appName,
                sourceBundleID: bundleID
            )
        }

        if let tiffData = pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiffData),
           let pngData = rep.representation(using: .png, properties: [:]) {
            return captureImage(
                pngData: pngData,
                pixelWidth: rep.pixelsWide,
                pixelHeight: rep.pixelsHigh,
                sourceAppName: appName,
                sourceBundleID: bundleID
            )
        }

        if let image = NSImage(pasteboard: pasteboard),
           let pngData = Self.pngData(from: image) {
            let dimensions = Self.imagePixelSize(from: pngData)
            return captureImage(
                pngData: pngData,
                pixelWidth: dimensions?.width,
                pixelHeight: dimensions?.height,
                sourceAppName: appName,
                sourceBundleID: bundleID
            )
        }

        return nil
    }

    // MARK: - Direct Capture API (also ideal for unit tests)

    @discardableResult
    public func captureText(
        _ text: String,
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        copiedAt: Date = .now
    ) -> ClipboardItemPayload? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Detect single-line URLs pasted as plain text.
        if !trimmed.contains(where: \.isNewline),
           !trimmed.contains(" "),
           let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased() {
            if scheme == "http" || scheme == "https", url.host != nil {
                return captureURL(url, sourceAppName: sourceAppName, sourceBundleID: sourceBundleID, copiedAt: copiedAt)
            }
            if scheme == "file" {
                return captureFileURLs([url], sourceAppName: sourceAppName, sourceBundleID: sourceBundleID, copiedAt: copiedAt)
            }
        }

        let isHexColor = Self.isHexColorString(trimmed)
        let kind: ClipboardContentKind = isHexColor ? .color : .text
        let previewTitle = Self.makeTextPreviewTitle(for: text)
        let byteCount = text.utf8.count
        let subtitle: String?
        if isHexColor {
            subtitle = "Hex color"
        } else {
            let lineCount = text.components(separatedBy: .newlines).count
            subtitle = lineCount > 1 ? "\(lineCount) lines · \(Self.formatBytes(byteCount))" : "\(text.count) chars"
        }

        let payload = ClipboardItemPayload(
            id: UUID().uuidString,
            kind: kind,
            text: text,
            sourceAppName: sourceAppName,
            sourceBundleID: sourceBundleID,
            copiedAt: copiedAt,
            previewTitle: previewTitle,
            previewSubtitle: subtitle,
            byteCount: byteCount,
            isPinned: false
        )
        return record(payload, imageHash: nil)
    }

    @discardableResult
    public func captureURL(
        _ url: URL,
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        copiedAt: Date = .now
    ) -> ClipboardItemPayload {
        let absolute = url.absoluteString
        let previewTitle = Self.makeURLPreviewTitle(for: url)
        let payload = ClipboardItemPayload(
            id: UUID().uuidString,
            kind: .url,
            text: absolute,
            url: url,
            sourceAppName: sourceAppName,
            sourceBundleID: sourceBundleID,
            copiedAt: copiedAt,
            previewTitle: previewTitle,
            previewSubtitle: absolute,
            byteCount: absolute.utf8.count,
            isPinned: false
        )
        return record(payload, imageHash: nil)
    }

    @discardableResult
    public func captureFileURLs(
        _ urls: [URL],
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        copiedAt: Date = .now
    ) -> ClipboardItemPayload? {
        guard !urls.isEmpty else { return nil }
        let standardized = urls.map { $0.standardizedFileURL }

        let previewTitle: String
        let previewSubtitle: String?
        if standardized.count == 1 {
            let file = standardized[0]
            previewTitle = file.lastPathComponent.isEmpty ? file.path : file.lastPathComponent
            previewSubtitle = file.deletingLastPathComponent().path
        } else {
            previewTitle = "\(standardized.count) files"
            previewSubtitle = standardized.prefix(3).map(\.lastPathComponent).joined(separator: ", ")
        }

        var totalBytes: Int = 0
        var hasSize = false
        for url in standardized {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                totalBytes += size
                hasSize = true
            }
        }

        let payload = ClipboardItemPayload(
            id: UUID().uuidString,
            kind: .file,
            text: standardized.map(\.path).joined(separator: "\n"),
            url: standardized.count == 1 ? standardized[0] : nil,
            fileURLs: standardized,
            sourceAppName: sourceAppName,
            sourceBundleID: sourceBundleID,
            copiedAt: copiedAt,
            previewTitle: previewTitle,
            previewSubtitle: previewSubtitle,
            byteCount: hasSize ? totalBytes : nil,
            isPinned: false
        )
        return record(payload, imageHash: nil)
    }

    @discardableResult
    public func captureImage(
        pngData: Data,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        copiedAt: Date = .now
    ) -> ClipboardItemPayload? {
        guard !pngData.isEmpty else { return nil }

        let digest = Self.sha256Hex(pngData)
        // Check if an identical image is already stored so we avoid writing duplicate PNG files.
        let existingDuplicate = storage.withLock { state -> ClipboardItemPayload? in
            for item in state.items where item.kind == .image {
                if state.imageHashes[item.id] == digest {
                    return item
                }
            }
            return nil
        }

        if let existing = existingDuplicate {
            let updated = ClipboardItemPayload(
                id: existing.id,
                kind: .image,
                imageData: nil,
                imagePath: existing.imagePath,
                sourceAppName: sourceAppName ?? existing.sourceAppName,
                sourceBundleID: sourceBundleID ?? existing.sourceBundleID,
                copiedAt: copiedAt,
                previewTitle: existing.previewTitle,
                previewSubtitle: existing.previewSubtitle,
                byteCount: existing.byteCount ?? pngData.count,
                isPinned: existing.isPinned
            )
            return record(updated, imageHash: digest)
        }

        let itemID = UUID().uuidString
        let imageURL = imagesDirectoryURL.appendingPathComponent("\(itemID).png", isDirectory: false)
        var storedPath: String?
        do {
            try FileManager.default.createDirectory(at: imagesDirectoryURL, withIntermediateDirectories: true)
            try pngData.write(to: imageURL, options: .atomic)
            storedPath = imageURL.path
        } catch {
            storedPath = nil
        }

        let dims: (width: Int, height: Int)?
        if let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 {
            dims = (pixelWidth, pixelHeight)
        } else {
            dims = Self.imagePixelSize(from: pngData)
        }

        let previewTitle: String
        if let dims {
            previewTitle = "Image \(dims.width)×\(dims.height)"
        } else {
            previewTitle = "Image"
        }

        let payload = ClipboardItemPayload(
            id: itemID,
            kind: .image,
            imageData: storedPath == nil ? pngData : nil,
            imagePath: storedPath,
            sourceAppName: sourceAppName,
            sourceBundleID: sourceBundleID,
            copiedAt: copiedAt,
            previewTitle: previewTitle,
            previewSubtitle: Self.formatBytes(pngData.count),
            byteCount: pngData.count,
            isPinned: false
        )
        return record(payload, imageHash: digest)
    }

    @discardableResult
    public func capture(item: ClipboardItemPayload) -> ClipboardItemPayload {
        let hash: String?
        if item.kind == .image, let data = item.imageData {
            hash = Self.sha256Hex(data)
        } else {
            hash = nil
        }
        return record(item, imageHash: hash)
    }

    // MARK: - Queries & Mutations

    public func allPayloads() -> [ClipboardItemPayload] {
        load(force: false)
        return storage.withLock { Self.sorted($0.items) }
    }

    public func payload(id: String) -> ClipboardItemPayload? {
        load(force: false)
        return storage.withLock { state in
            state.items.first { $0.id == id }
        }
    }

    /// Returns clipboard history as `TargetItem`s (pinned first, then newest first),
    /// optionally fuzzy-filtered using pre-indexed `PreparedSearchEntry` fields for
    /// sub-millisecond performance with zero disk I/O per keystroke.
    public func items(query: String = "") -> [TargetItem] {
        load(force: false)
        let snapshot = storage.withLock { state -> (items: [ClipboardItemPayload], indexed: [String: IndexedClipboardEntry]) in
            (state.items, state.indexedByID)
        }
        let sortedItems = snapshot.items
        let indexedMap = snapshot.indexed
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            return sortedItems.map { item in
                indexedMap[item.id]?.baseTarget ?? makeTargetItem(for: item, score: 0, matchedRanges: [])
            }
        }

        let preparedQuery = FuzzyMatcher.prepareQuery(trimmed)
        var results: [(item: ClipboardItemPayload, baseTarget: TargetItem, score: Double, ranges: [MatchedRange])] = []
        results.reserveCapacity(sortedItems.count)

        for item in sortedItems {
            let entry = indexedMap[item.id] ?? makeIndexedEntry(for: item)
            guard let best = FuzzyMatcher.matchBest(
                preparedQuery: preparedQuery,
                title: entry.titleEntry,
                aliases: entry.aliasEntries,
                subtitle: entry.subtitleEntry
            ) else {
                continue
            }

            let pinBoost = item.isPinned ? 50.0 : 0.0
            results.append((
                item: item,
                baseTarget: entry.baseTarget,
                score: best.result.score + pinBoost,
                ranges: best.matchedTitle ? best.result.matchedRanges : []
            ))
        }

        results.sort { lhs, rhs in
            if lhs.item.isPinned != rhs.item.isPinned {
                return lhs.item.isPinned && !rhs.item.isPinned
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.item.copiedAt > rhs.item.copiedAt
        }

        return results.map { match in
            var target = match.baseTarget
            target.matchScore = match.score
            target.matchedRanges = match.ranges
            return target
        }
    }

    public func pin(id: String) {
        setPinned(true, for: id)
    }

    public func unpin(id: String) {
        setPinned(false, for: id)
    }

    public func togglePin(id: String) {
        load(force: false)
        let snapshot: [ClipboardItemPayload]? = storage.withLock { state in
            guard let idx = state.items.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            let current = state.items[idx]
            let updated = Self.copy(current, isPinned: !current.isPinned)
            state.items[idx] = updated
            state.indexedByID[id] = Self.buildIndexedEntry(for: updated)
            state.items = Self.sorted(state.items)
            return state.items
        }
        guard let snapshot else { return }
        if autoSave { save(snapshot) }
        onChange?()
    }

    public func delete(id: String) {
        load(force: false)
        let outcome: (snapshot: [ClipboardItemPayload], removedImagePath: String?)? = storage.withLock { state in
            guard let idx = state.items.firstIndex(where: { $0.id == id }) else { return nil }
            let removed = state.items.remove(at: idx)
            state.indexedByID.removeValue(forKey: id)
            state.imageHashes.removeValue(forKey: id)
            return (state.items, removed.imagePath)
        }
        guard let outcome else { return }
        if let removedImagePath = outcome.removedImagePath {
            removeImageFileIfOwned(at: removedImagePath)
        }
        if autoSave { save(outcome.snapshot) }
        onChange?()
    }

    public func clearUnpinned() {
        load(force: false)
        let outcome: (snapshot: [ClipboardItemPayload], removedPaths: [String]) = storage.withLock { state in
            let kept = state.items.filter(\.isPinned)
            let removed = state.items.filter { !$0.isPinned }
            var paths: [String] = []
            for item in removed {
                state.indexedByID.removeValue(forKey: item.id)
                state.imageHashes.removeValue(forKey: item.id)
                if let path = item.imagePath {
                    paths.append(path)
                }
            }
            state.items = Self.sorted(kept)
            return (state.items, paths)
        }
        for path in outcome.removedPaths {
            removeImageFileIfOwned(at: path)
        }
        if autoSave { save(outcome.snapshot) }
        onChange?()
    }

    public func clearAll() {
        let removedPaths = storage.withLock { state -> [String] in
            let paths = state.items.compactMap(\.imagePath)
            state.items = []
            state.indexedByID = [:]
            state.imageHashes = [:]
            state.loaded = true
            return paths
        }
        for path in removedPaths {
            removeImageFileIfOwned(at: path)
        }
        if autoSave { save([]) }
        onChange?()
    }

    /// Loads image bytes for an image clipboard item from inline `imageData` or its `imagePath`.
    public func loadImageData(for item: ClipboardItemPayload) -> Data? {
        if let data = item.imageData {
            return data
        }
        if let path = item.imagePath {
            return try? Data(contentsOf: URL(fileURLWithPath: path))
        }
        return nil
    }

    /// Writes `item` to `NSPasteboard.general` without dismissing Flit or synthesizing Cmd+V.
    /// Marks the write with `selfWrittenPasteboardType` so monitoring does not duplicate it.
    @MainActor
    @discardableResult
    public func copyToPasteboard(item: ClipboardItemPayload) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        var didWrite = false
        switch item.kind {
        case .text, .color:
            didWrite = pasteboard.setString(item.text ?? item.previewTitle, forType: .string)
        case .url:
            if let url = item.url {
                didWrite = pasteboard.writeObjects([url as NSURL])
                _ = pasteboard.setString(url.absoluteString, forType: .string)
            } else {
                didWrite = pasteboard.setString(item.text ?? item.previewTitle, forType: .string)
            }
        case .file:
            if let urls = item.fileURLs, !urls.isEmpty {
                didWrite = pasteboard.writeObjects(urls as [NSURL])
            } else {
                didWrite = pasteboard.setString(item.text ?? item.previewTitle, forType: .string)
            }
        case .image:
            if let data = loadImageData(for: item) {
                if let image = NSImage(data: data) {
                    didWrite = pasteboard.writeObjects([image])
                } else {
                    didWrite = pasteboard.setData(data, forType: .png)
                }
            }
        }

        if didWrite {
            pasteboard.addTypes([Self.selfWrittenPasteboardType], owner: nil)
            pasteboard.setString(item.id, forType: Self.selfWrittenPasteboardType)
            let newCount = pasteboard.changeCount
            storage.withLock { $0.lastChangeCount = newCount }
        }
        return didWrite
    }

    // MARK: - Persistence

    public func load(force: Bool = false) {
        let alreadyLoaded = storage.withLock { $0.loaded }
        guard force || !alreadyLoaded else { return }

        var decoded: [ClipboardItemPayload] = []
        if let data = try? Data(contentsOf: historyFileURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let list = try? decoder.decode([ClipboardItemPayload].self, from: data) {
                decoded = Self.sorted(list)
            }
        }

        var hashes: [String: String] = [:]
        for item in decoded where item.kind == .image {
            if let data = item.imageData {
                hashes[item.id] = Self.sha256Hex(data)
            } else if let path = item.imagePath,
                      let fileData = try? Data(contentsOf: URL(fileURLWithPath: path)) {
                hashes[item.id] = Self.sha256Hex(fileData)
            }
        }

        var indexed: [String: IndexedClipboardEntry] = [:]
        indexed.reserveCapacity(decoded.count)
        for item in decoded {
            indexed[item.id] = Self.buildIndexedEntry(for: item)
        }

        let finalDecoded = decoded
        let finalIndexed = indexed
        let finalHashes = hashes

        storage.withLock { state in
            state.items = finalDecoded
            state.indexedByID = finalIndexed
            state.imageHashes = finalHashes
            state.loaded = true
        }
    }

    public func flush() {
        let snapshot = storage.withLock { $0.items }
        save(snapshot)
    }

    // MARK: - ActionProvider

    public func actions() -> [FlitAction] {
        [
            FlitAction(
                id: Self.actionID,
                title: "Clipboard",
                aliases: ["clip", "cb", "history", "paste"],
                subtitle: "Search clipboard history",
                kind: .clipboard,
                icon: .sfSymbol(name: "doc.on.clipboard", tintHex: "#5B8DEF"),
                requiresTarget: true,
                supportsRichPrototype: .clipboard,
                placeholder: "Search clipboard...",
                providerID: id,
                basePriority: 80
            )
        ]
    }

    public func targetsSync(for action: FlitAction, query: String) -> [TargetItem]? {
        items(query: query)
    }

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        targetsSync(for: action, query: query) ?? []
    }

    public func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        guard let target else {
            throw FlitActionError.missingTarget(actionTitle: action.title)
        }
        guard case .clipboardItem(let payload) = target.payload else {
            throw FlitActionError.invalidPayload(expected: "clipboardItem")
        }
        if payload.kind == .image,
           payload.imageData == nil,
           let path = payload.imagePath,
           !FileManager.default.fileExists(atPath: path) {
            return .error("Image file is no longer available.")
        }
        // `ActionExecutor` handles hiding, reactivating the frontmost app, and Cmd+V pasting
        // when `autoPasteRichTargets` is enabled.
        return .success("Selected \(payload.previewTitle)")
    }

    // MARK: - Internal Helpers

    private func setPinned(_ pinned: Bool, for id: String) {
        load(force: false)
        let snapshot: [ClipboardItemPayload]? = storage.withLock { state in
            guard let idx = state.items.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            let current = state.items[idx]
            guard current.isPinned != pinned else { return nil }
            let updated = Self.copy(current, isPinned: pinned)
            state.items[idx] = updated
            state.indexedByID[id] = Self.buildIndexedEntry(for: updated)
            state.items = Self.sorted(state.items)
            return state.items
        }
        guard let snapshot else { return }
        if autoSave { save(snapshot) }
        onChange?()
    }

    private func record(_ incoming: ClipboardItemPayload, imageHash: String?) -> ClipboardItemPayload {
        load(force: false)

        let result: (stored: ClipboardItemPayload, snapshot: [ClipboardItemPayload], evictedPaths: [String]) = storage.withLock { state in
            var stored = incoming

            if let existingIndex = state.items.firstIndex(where: { Self.isDuplicate($0, incoming, hashes: state.imageHashes, incomingHash: imageHash) }) {
                let existing = state.items.remove(at: existingIndex)
                stored = ClipboardItemPayload(
                    id: existing.id,
                    kind: incoming.kind,
                    text: incoming.text ?? existing.text,
                    url: incoming.url ?? existing.url,
                    imageData: incoming.imageData ?? existing.imageData,
                    imagePath: existing.imagePath ?? incoming.imagePath,
                    fileURLs: incoming.fileURLs ?? existing.fileURLs,
                    sourceAppName: incoming.sourceAppName ?? existing.sourceAppName,
                    sourceBundleID: incoming.sourceBundleID ?? existing.sourceBundleID,
                    copiedAt: incoming.copiedAt,
                    previewTitle: incoming.previewTitle,
                    previewSubtitle: incoming.previewSubtitle ?? existing.previewSubtitle,
                    byteCount: incoming.byteCount ?? existing.byteCount,
                    isPinned: existing.isPinned
                )
            }

            state.items.insert(stored, at: 0)
            state.indexedByID[stored.id] = Self.buildIndexedEntry(for: stored)
            if let imageHash {
                state.imageHashes[stored.id] = imageHash
            }

            state.items = Self.sorted(state.items)

            // Enforce maxUnpinnedItems while always retaining pinned entries.
            var unpinnedCount = 0
            var kept: [ClipboardItemPayload] = []
            var evictedPaths: [String] = []
            kept.reserveCapacity(state.items.count)
            for item in state.items {
                if item.isPinned {
                    kept.append(item)
                } else {
                    unpinnedCount += 1
                    if unpinnedCount <= maxUnpinnedItems {
                        kept.append(item)
                    } else {
                        state.indexedByID.removeValue(forKey: item.id)
                        state.imageHashes.removeValue(forKey: item.id)
                        if let path = item.imagePath {
                            evictedPaths.append(path)
                        }
                    }
                }
            }
            state.items = kept

            return (stored, kept, evictedPaths)
        }

        for path in result.evictedPaths {
            removeImageFileIfOwned(at: path)
        }
        if autoSave { save(result.snapshot) }
        onChange?()
        return result.stored
    }

    private func makeIndexedEntry(for payload: ClipboardItemPayload) -> IndexedClipboardEntry {
        Self.buildIndexedEntry(for: payload)
    }

    private func makeTargetItem(
        for payload: ClipboardItemPayload,
        score: Double,
        matchedRanges: [MatchedRange]
    ) -> TargetItem {
        var item = Self.buildTargetItem(for: payload)
        item.matchScore = score
        item.matchedRanges = matchedRanges
        return item
    }

    private static func buildIndexedEntry(for payload: ClipboardItemPayload) -> IndexedClipboardEntry {
        var aliases: [PreparedSearchEntry] = []
        if let text = payload.text, text != payload.previewTitle {
            // Cap indexing of huge multi-megabyte blobs to first 512 chars for instant search.
            let indexedText = text.count > 512 ? String(text.prefix(512)) : text
            aliases.append(PreparedSearchEntry(indexedText))
        }
        if let urlString = payload.url?.absoluteString {
            aliases.append(PreparedSearchEntry(urlString))
        }
        if let appName = payload.sourceAppName, !appName.isEmpty {
            aliases.append(PreparedSearchEntry(appName))
        }
        if let fileURLs = payload.fileURLs {
            aliases.append(contentsOf: fileURLs.map { PreparedSearchEntry($0.lastPathComponent) })
        }
        aliases.append(PreparedSearchEntry(payload.kind.rawValue))

        let subtitleEntry = payload.previewSubtitle.flatMap { sub in
            sub.isEmpty ? nil : PreparedSearchEntry(sub.count > 256 ? String(sub.prefix(256)) : sub)
        }

        return IndexedClipboardEntry(
            baseTarget: buildTargetItem(for: payload),
            titleEntry: PreparedSearchEntry(payload.previewTitle),
            aliasEntries: aliases,
            subtitleEntry: subtitleEntry
        )
    }

    private static func buildTargetItem(for payload: ClipboardItemPayload) -> TargetItem {
        let icon: IconSpec
        switch payload.kind {
        case .text:
            icon = .sfSymbol(name: "doc.text", tintHex: "#8E8E93")
        case .url:
            icon = .sfSymbol(name: "link", tintHex: "#5B8DEF")
        case .image:
            if let path = payload.imagePath {
                icon = .filePath(path)
            } else {
                icon = .sfSymbol(name: "photo", tintHex: "#AF52DE")
            }
        case .file:
            if let first = payload.fileURLs?.first {
                icon = .filePath(first.path)
            } else {
                icon = .sfSymbol(name: "doc", tintHex: "#8E8E93")
            }
        case .color:
            icon = .sfSymbol(name: "circle.fill", tintHex: payload.text?.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let kindHint: String
        if let app = payload.sourceAppName, !app.isEmpty {
            kindHint = payload.isPinned ? "Pinned · \(app)" : app
        } else {
            let label = payload.kind.rawValue.capitalized
            kindHint = payload.isPinned ? "Pinned · \(label)" : label
        }

        return TargetItem(
            id: "clipboard:\(payload.id)",
            title: payload.previewTitle,
            subtitle: payload.previewSubtitle,
            kindHint: kindHint,
            icon: icon,
            payload: .clipboardItem(payload),
            matchScore: 0,
            matchedRanges: []
        )
    }

    private func save(_ items: [ClipboardItemPayload]) {
        do {
            try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(items)
            try data.write(to: historyFileURL, options: .atomic)
        } catch {
            // Persistence failures should not crash or interrupt clipboard tracking.
        }
    }

    private func removeImageFileIfOwned(at path: String) {
        let imagesPrefix = imagesDirectoryURL.standardizedFileURL.path
        let candidate = URL(fileURLWithPath: path).standardizedFileURL
        guard candidate.path.hasPrefix(imagesPrefix) else { return }
        try? FileManager.default.removeItem(at: candidate)
    }

    private static func sorted(_ items: [ClipboardItemPayload]) -> [ClipboardItemPayload] {
        items.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned && !rhs.isPinned
            }
            return lhs.copiedAt > rhs.copiedAt
        }
    }

    private static func copy(_ item: ClipboardItemPayload, isPinned: Bool) -> ClipboardItemPayload {
        ClipboardItemPayload(
            id: item.id,
            kind: item.kind,
            text: item.text,
            url: item.url,
            imageData: item.imageData,
            imagePath: item.imagePath,
            fileURLs: item.fileURLs,
            sourceAppName: item.sourceAppName,
            sourceBundleID: item.sourceBundleID,
            copiedAt: item.copiedAt,
            previewTitle: item.previewTitle,
            previewSubtitle: item.previewSubtitle,
            byteCount: item.byteCount,
            isPinned: isPinned
        )
    }

    private static func isDuplicate(
        _ existing: ClipboardItemPayload,
        _ incoming: ClipboardItemPayload,
        hashes: [String: String],
        incomingHash: String?
    ) -> Bool {
        if existing.id == incoming.id { return true }
        guard existing.kind == incoming.kind else { return false }
        switch incoming.kind {
        case .text, .color:
            return existing.text == incoming.text
        case .url:
            let lhs = existing.url?.absoluteString ?? existing.text
            let rhs = incoming.url?.absoluteString ?? incoming.text
            return lhs != nil && lhs == rhs
        case .file:
            return existing.fileURLs == incoming.fileURLs && existing.fileURLs != nil
        case .image:
            if let incomingHash, let existingHash = hashes[existing.id] {
                return existingHash == incomingHash
            }
            if let lhs = existing.imagePath, let rhs = incoming.imagePath {
                return lhs == rhs
            }
            return false
        }
    }

    private static func makeTextPreviewTitle(for text: String) -> String {
        let singleLine = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard singleLine.count > 80 else { return singleLine }
        return String(singleLine.prefix(80)) + "…"
    }

    private static func makeURLPreviewTitle(for url: URL) -> String {
        guard let host = url.host, !host.isEmpty else {
            return url.absoluteString
        }
        let path = url.path
        if path.isEmpty || path == "/" {
            return host
        }
        let combined = host + path
        guard combined.count > 64 else { return combined }
        return String(combined.prefix(64)) + "…"
    }

    private static func isHexColorString(_ string: String) -> Bool {
        guard string.hasPrefix("#") else { return false }
        let hex = string.dropFirst()
        guard hex.count == 3 || hex.count == 4 || hex.count == 6 || hex.count == 8 else { return false }
        return hex.allSatisfy { $0.isHexDigit }
    }

    private static func formatBytes(_ count: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(count))
    }

    private static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func imagePixelSize(from data: Data) -> (width: Int, height: Int)? {
        guard let rep = NSBitmapImageRep(data: data), rep.pixelsWide > 0, rep.pixelsHigh > 0 else {
            return nil
        }
        return (rep.pixelsWide, rep.pixelsHigh)
    }

    private static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }
        return rep.representation(using: .png, properties: [:])
    }
}
