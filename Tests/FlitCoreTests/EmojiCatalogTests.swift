import Foundation
import Testing
@testable import FlitCore

@Suite("EmojiCatalog")
struct EmojiCatalogTests {
    @Test("Contains 500+ distinct emojis covering all 9 content categories")
    func catalogCoverage() {
        let catalog = EmojiCatalog(recentsFileURL: nil, autoSave: false)
        #expect(catalog.count >= 500)

        let entries = catalog.allEntries()
        let uniqueChars = Set(entries.map(\.character))
        #expect(uniqueChars.count == entries.count)

        let contentCategories: [EmojiCategory] = [
            .smileys, .people, .animals, .food, .travel, .activities, .objects, .symbols, .flags,
        ]
        for category in contentCategories {
            let bucket = catalog.entries(in: category)
            #expect(!bucket.isEmpty, "Expected non-empty category: \(category.displayName)")
        }
    }

    @Test("Searches by name, keyword, and shortcode accurately")
    func searchAccuracy() {
        let catalog = EmojiCatalog(recentsFileURL: nil, autoSave: false)

        let rocketHits = catalog.search(query: "rocket")
        #expect(rocketHits.first?.title.localizedCaseInsensitiveContains("rocket") == true)
        #expect(rocketHits.contains(where: { $0.icon == .emoji("🚀") }))

        let fireHits = catalog.search(query: "fire")
        #expect(fireHits.contains(where: { $0.icon == .emoji("🔥") }))

        let thumbsHits = catalog.search(query: "thumbs up")
        #expect(thumbsHits.contains(where: { $0.icon == .emoji("👍") }))

        let categoryFiltered = catalog.search(query: "heart", category: .symbols)
        #expect(!categoryFiltered.isEmpty)
        for item in categoryFiltered {
            if case .emoji(let payload) = item.payload {
                #expect(payload.category == .symbols)
            }
        }
    }

    @Test("Records recents, surfaces them first on empty query, and persists JSON to temp file")
    func recentsPersistence() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-emoji-tests-\(UUID().uuidString)", isDirectory: true)
        let recentsURL = tempDir.appendingPathComponent("emoji-recents.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let catalog1 = EmojiCatalog(recentsFileURL: recentsURL, maxRecents: 10, autoSave: true)
        catalog1.recordRecent("🚀")
        catalog1.recordRecent("✨")
        catalog1.recordRecent("🚀") // Most recent moves to front without duplicating

        #expect(catalog1.recentCharacters() == ["🚀", "✨"])
        #expect(FileManager.default.fileExists(atPath: recentsURL.path))

        let emptySearch = catalog1.search(query: "")
        #expect(emptySearch.first?.icon == .emoji("🚀"))
        #expect(emptySearch.dropFirst().first?.icon == .emoji("✨"))

        let recentOnly = catalog1.search(query: "", category: .recent)
        #expect(recentOnly.count == 2)

        // Fresh instance loads persisted recents from disk.
        let catalog2 = EmojiCatalog(recentsFileURL: recentsURL, maxRecents: 10, autoSave: false)
        catalog2.loadRecents(force: true)
        #expect(catalog2.recentCharacters() == ["🚀", "✨"])
    }

    @Test("Performance: <1ms average per query across full 500+ emoji catalog")
    func searchPerformance() {
        let catalog = EmojiCatalog(recentsFileURL: nil, autoSave: false)
        let queries = ["rocket", "fire", "heart", "smile", "coffee", "flag", "star", "mac"]

        let clock = ContinuousClock()
        let start = clock.now
        var totalHits = 0
        for q in queries {
            totalHits += catalog.search(query: q, category: .all, limit: 200).count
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
        #expect(avgMs < thresholdMs, "EmojiCatalog avg query took \(avgMs)ms (limit: \(thresholdMs)ms)")
    }
}
