import AppKit
import Foundation
import Testing
@testable import FlitCore

@Suite("ClipboardStore")
struct ClipboardStoreTests {
    // 1×1 transparent PNG bytes.
    private static let samplePNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=")!

    private func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-clipboard-tests-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("Captures text, URL, color hex, file URL, and image entries")
    func captureKinds() {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(storageDirectory: dir, autoSave: false)
        let textItem = store.captureText("Hello Flit", sourceAppName: "Notes", sourceBundleID: "com.apple.Notes")
        let urlItem = store.captureText("https://example.com/flit", sourceAppName: "Safari", sourceBundleID: "com.apple.Safari")
        let colorItem = store.captureText("#3B82F6", sourceAppName: "Figma")
        let fileItem = store.captureFileURLs([URL(fileURLWithPath: "/tmp/demo.txt")], sourceAppName: "Finder")
        let imageItem = store.captureImage(pngData: Self.samplePNG, pixelWidth: 1, pixelHeight: 1, sourceAppName: "Preview")

        #expect(textItem?.kind == .text)
        #expect(urlItem?.kind == .url)
        #expect(colorItem?.kind == .color)
        #expect(fileItem?.kind == .file)
        #expect(imageItem?.kind == .image)

        if let imageItem {
            let loaded = store.loadImageData(for: imageItem)
            #expect(loaded == Self.samplePNG)
        }
        #expect(store.allPayloads().count == 5)
    }

    @Test("Deduplicates items, moves existing match to top, and preserves pin status")
    func dedupeAndPinOrder() {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(storageDirectory: dir, autoSave: false)
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        let first = store.captureText("Alpha", copiedAt: base)!
        _ = store.captureText("Beta", copiedAt: base.addingTimeInterval(1))
        store.pin(id: first.id)

        // Re-capturing Alpha should not duplicate and must keep it pinned.
        let dup = store.captureText("Alpha", copiedAt: base.addingTimeInterval(2))!
        #expect(dup.id == first.id)
        #expect(dup.isPinned == true)
        #expect(store.allPayloads().count == 2)

        _ = store.captureText("Gamma", copiedAt: base.addingTimeInterval(3))
        let ordered = store.allPayloads()
        #expect(ordered.first?.previewTitle == "Alpha") // Pinned stays first

        store.togglePin(id: first.id)
        #expect(store.payload(id: first.id)?.isPinned == false)
    }

    @Test("Delete, clearUnpinned, maxUnpinnedItems cap, and JSON persistence round-trip")
    func deleteCapAndPersistence() {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store1 = ClipboardStore(storageDirectory: dir, maxUnpinnedItems: 5, autoSave: true)
        let pinned = store1.captureText("Keep me pinned")!
        store1.pin(id: pinned.id)

        let img = store1.captureImage(pngData: Self.samplePNG, pixelWidth: 1, pixelHeight: 1)!
        if let imagePath = img.imagePath {
            #expect(FileManager.default.fileExists(atPath: imagePath))
        }

        // Delete image and confirm its file is removed.
        store1.delete(id: img.id)
        #expect(store1.payload(id: img.id) == nil)
        if let imagePath = img.imagePath {
            #expect(!FileManager.default.fileExists(atPath: imagePath))
        }

        // Capture 8 unpinned items; cap of 5 must keep pinned + 5 newest unpinned.
        for i in 0..<8 {
            _ = store1.captureText("Entry \(i)")
        }
        let afterCap = store1.allPayloads()
        #expect(afterCap.count == 6)
        #expect(afterCap.contains(where: { $0.id == pinned.id && $0.isPinned }))

        // Fresh store loads persisted JSON cleanly.
        let store2 = ClipboardStore(storageDirectory: dir, maxUnpinnedItems: 5, autoSave: false)
        store2.load(force: true)
        #expect(store2.allPayloads().count == 6)
        #expect(store2.payload(id: pinned.id)?.isPinned == true)

        store2.clearUnpinned()
        #expect(store2.allPayloads().count == 1)
        #expect(store2.allPayloads().first?.id == pinned.id)
    }

    @Test("Performance: <1ms average per query across 200 clipboard items")
    func searchPerformance() {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(storageDirectory: dir, maxUnpinnedItems: 200, autoSave: false)
        for i in 0..<200 {
            _ = store.captureText(
                "Clipboard snippet number \(i) for project Flit launcher token\(i)",
                sourceAppName: i % 2 == 0 ? "Xcode" : "Safari"
            )
        }

        let queries = ["snip", "flit", "xcode", "safari", "token15", "launcher", "99", "zzmiss"]
        let clock = ContinuousClock()
        let start = clock.now
        var totalHits = 0
        for q in queries {
            totalHits += store.items(query: q).count
        }
        let elapsed = start.duration(to: clock.now)
        let totalMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        let avgMs = totalMs / Double(queries.count)

        #expect(totalHits > 0)
        #if DEBUG
        let thresholdMs = 10.0
        #else
        let thresholdMs = 1.0
        #endif
        #expect(avgMs < thresholdMs, "ClipboardStore avg query across 200 items took \(avgMs)ms (limit: \(thresholdMs)ms)")
    }

    @Test("Ignores concealed, transient, auto-generated, and 1Password pasteboard markers")
    func ignoresSensitivePasteboardMarkers() {
        #expect(ClipboardStore.shouldIgnorePasteboardTypes([.string]) == false)
        #expect(ClipboardStore.shouldIgnorePasteboardTypes([.png]) == false)
        #expect(ClipboardStore.shouldIgnorePasteboardTypes(nil) == false)

        #expect(ClipboardStore.shouldIgnorePasteboardTypes([
            .string,
            NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        ]) == true)
        #expect(ClipboardStore.shouldIgnorePasteboardTypes([
            .string,
            NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        ]) == true)
        #expect(ClipboardStore.shouldIgnorePasteboardTypes([
            .string,
            NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
        ]) == true)
        #expect(ClipboardStore.shouldIgnorePasteboardTypes([
            .string,
            NSPasteboard.PasteboardType("com.agilebits.onepassword")
        ]) == true)
        #expect(ClipboardStore.shouldIgnorePasteboardTypes([
            .string,
            ClipboardStore.selfWrittenPasteboardType
        ]) == true)
    }

    @Test("Applies 0700/0600 POSIX permissions and excludes clipboard storage from backups")
    func protectsStoragePermissionsAndBackupFlag() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(storageDirectory: dir, autoSave: true)
        _ = store.captureText("Secret note")
        let img = try #require(store.captureImage(pngData: Self.samplePNG, pixelWidth: 1, pixelHeight: 1))
        let imagePath = try #require(img.imagePath)

        let fm = FileManager.default
        let dirAttrs = try fm.attributesOfItem(atPath: dir.path)
        let dirMode = (dirAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(dirMode == 0o700)

        let imagesDirAttrs = try fm.attributesOfItem(atPath: store.imagesDirectoryURL.path)
        let imagesDirMode = (imagesDirAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(imagesDirMode == 0o700)

        let historyAttrs = try fm.attributesOfItem(atPath: store.historyFileURL.path)
        let historyMode = (historyAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(historyMode == 0o600)

        let imageAttrs = try fm.attributesOfItem(atPath: imagePath)
        let imageMode = (imageAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(imageMode == 0o600)

        let xattrSize = getxattr(dir.path, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, 0)
        #expect(xattrSize > 0)
    }

    @Test("Excluded apps block new captures, hide existing items non-destructively, and support name fallback")
    func excludedAppsBlockAndHide() {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(storageDirectory: dir, autoSave: false)
        // Seed existing items before exclusion.
        let seededExcluded = store.captureText("Old secret", sourceAppName: "SecretApp", sourceBundleID: "com.example.secret")
        let seededAllowed = store.captureText("Public note", sourceAppName: "Notes", sourceBundleID: "com.apple.Notes")
        let seededNameOnly = store.captureText("Name only copy", sourceAppName: "SecretApp", sourceBundleID: nil)
        let seededSameNameOtherBundle = store.captureText("Different bundle", sourceAppName: "SecretApp", sourceBundleID: "com.other.app")
        #expect(seededExcluded != nil)
        #expect(seededAllowed != nil)
        #expect(seededNameOnly != nil)
        #expect(seededSameNameOtherBundle != nil)

        // Exclude SecretApp by bundle ID + name.
        store.setExcludedApps([
            ClipboardExcludedApp(bundleIdentifier: "com.example.secret", name: "SecretApp")
        ])

        // New captures of every kind from the excluded bundle ID are ignored.
        #expect(store.captureText("Blocked text", sourceAppName: "SecretApp", sourceBundleID: "com.example.secret") == nil)
        #expect(store.captureURL(URL(string: "https://example.com")!, sourceAppName: "SecretApp", sourceBundleID: "com.example.secret") == nil)
        #expect(store.captureFileURLs([URL(fileURLWithPath: "/tmp/a.txt")], sourceAppName: "SecretApp", sourceBundleID: "com.example.secret") == nil)
        #expect(store.captureImage(pngData: Self.samplePNG, pixelWidth: 1, pixelHeight: 1, sourceAppName: "SecretApp", sourceBundleID: "com.example.secret") == nil)

        // Existing matching items are hidden from items(query:).
        let visibleTitles = store.items().map(\.title)
        #expect(!visibleTitles.contains("Old secret"))
        #expect(!visibleTitles.contains("Name only copy"))
        #expect(visibleTitles.contains("Public note"))
        #expect(visibleTitles.contains("Different bundle"))

        // Un-excluding restores previously stored items.
        store.setExcludedApps([])
        let restoredTitles = store.items().map(\.title)
        #expect(restoredTitles.contains("Old secret"))
        #expect(restoredTitles.contains("Name only copy"))
        #expect(store.allPayloads().count == 4)
    }
}
