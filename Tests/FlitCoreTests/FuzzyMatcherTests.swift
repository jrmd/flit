import Foundation
import Testing
@testable import FlitCore

@Suite("FuzzyMatcher")
struct FuzzyMatcherTests {
    @Test("Empty and whitespace queries return neutral match with score 0")
    func emptyQuery() {
        for query in ["", "   ", "\t\n"] {
            let result = FuzzyMatcher.match(query: query, in: "Safari")
            #expect(result != nil)
            #expect(result?.score == 0)
            #expect(result?.matchedOffsets.isEmpty == true)
            #expect(result?.matchedRanges.isEmpty == true)
            #expect(result?.isExact == false)
            #expect(result?.isPrefix == false)
        }
    }

    @Test("Non-matching queries and overly long queries return nil")
    func nonMatch() {
        #expect(FuzzyMatcher.match(query: "xyz", in: "Safari") == nil)
        #expect(FuzzyMatcher.match(query: "safariii", in: "Safari") == nil) // edit distance 2 > 1-typo tolerance
        #expect(FuzzyMatcher.match(query: "a", in: "") == nil)
        #expect(FuzzyMatcher.match(query: "fa", in: "Finder") == nil)
    }

    @Test("Exact match outranks prefix which outranks word-boundary and subsequence")
    func rankingOrder() {
        let exact = FuzzyMatcher.match(query: "open", in: "open")
        let prefix = FuzzyMatcher.match(query: "open", in: "Open with")
        let wordBoundary = FuzzyMatcher.match(query: "find", in: "Reveal in Finder")
        let nonBoundaryContiguous = FuzzyMatcher.match(query: "inde", in: "Finder")
        let scattered = FuzzyMatcher.match(query: "rnf", in: "Reveal in Finder")

        #expect(exact != nil)
        #expect(prefix != nil)
        #expect(wordBoundary != nil)
        #expect(nonBoundaryContiguous != nil)
        #expect(scattered != nil)

        #expect(exact!.isExact == true)
        #expect(exact!.isPrefix == true)
        #expect(prefix!.isExact == false)
        #expect(prefix!.isPrefix == true)

        #expect(exact!.score > prefix!.score)
        #expect(prefix!.score > wordBoundary!.score)
        #expect(wordBoundary!.score > nonBoundaryContiguous!.score)
        #expect(nonBoundaryContiguous!.score > scattered!.score)
    }

    @Test("Case-insensitivity and diacritic folding match cleanly with exact-case bonus")
    func caseInsensitivity() {
        let lower = FuzzyMatcher.match(query: "safari", in: "Safari")
        let exactCase = FuzzyMatcher.match(query: "Safari", in: "Safari")
        let upper = FuzzyMatcher.match(query: "SAFARI", in: "Safari")
        let diacritic = FuzzyMatcher.match(query: "cafe", in: "Café")

        #expect(lower != nil)
        #expect(exactCase != nil)
        #expect(upper != nil)
        #expect(diacritic != nil)

        #expect(lower!.isExact == true)
        #expect(exactCase!.score > lower!.score)
        #expect(lower!.matchedOffsets == [0, 1, 2, 3, 4, 5])
        #expect(diacritic!.isExact == true)
    }

    @Test("Matched offsets, merged ranges, and stringIndexRange align accurately")
    func offsetsAndRanges() {
        #expect(FuzzyMatcher.mergeRanges([]) == [])
        #expect(FuzzyMatcher.mergeRanges([0, 1, 2, 5, 6, 9]) == [
            MatchedRange(lowerBound: 0, upperBound: 3),
            MatchedRange(lowerBound: 5, upperBound: 7),
            MatchedRange(lowerBound: 9, upperBound: 10),
        ])

        let candidate = "Reveal in Finder"
        let match = FuzzyMatcher.match(query: "rif", in: candidate)
        #expect(match != nil)
        #expect(match!.matchedOffsets == [0, 7, 10])
        #expect(match!.matchedRanges == [
            MatchedRange(lowerBound: 0, upperBound: 1),
            MatchedRange(lowerBound: 7, upperBound: 8),
            MatchedRange(lowerBound: 10, upperBound: 11),
        ])

        let extracted = match!.matchedRanges.compactMap { $0.stringIndexRange(in: candidate).map { String(candidate[$0]) } }
        #expect(extracted == ["R", "i", "F"])

        // Out-of-bounds and empty ranges return nil.
        #expect(MatchedRange(lowerBound: 0, upperBound: 0).stringIndexRange(in: "abc") == nil)
        #expect(MatchedRange(lowerBound: 2, upperBound: 10).stringIndexRange(in: "abc") == nil)
        #expect(MatchedRange(lowerBound: -1, upperBound: 2).stringIndexRange(in: "abc") == nil)

        // Unicode / multi-byte Character offset safety.
        let accented = "Café Notes"
        let unicodeMatch = FuzzyMatcher.match(query: "cn", in: accented)
        #expect(unicodeMatch != nil)
        let unicodeSlices = unicodeMatch!.matchedRanges.compactMap { $0.stringIndexRange(in: accented).map { String(accented[$0]) } }
        #expect(unicodeSlices == ["C", "N"])
    }

    @Test("matchBest prefers title over alias over subtitle")
    func matchBestPriority() {
        let titleHit = FuzzyMatcher.matchBest(query: "emoji", title: "Emoji", aliases: ["em"], subtitle: "emoji picker")
        #expect(titleHit?.matchedTitle == true)
        #expect(titleHit?.matchedAlias == nil)

        let aliasHit = FuzzyMatcher.matchBest(query: "nosleep", title: "Caffeinate", aliases: ["nosleep", "awake"], subtitle: "Keep Mac awake")
        #expect(aliasHit?.matchedTitle == false)
        #expect(aliasHit?.matchedAlias == "nosleep")

        let subtitleHit = FuzzyMatcher.matchBest(query: "history", title: "Paste", aliases: [], subtitle: "Clipboard history")
        #expect(subtitleHit?.matchedTitle == false)
        #expect(subtitleHit?.matchedAlias == nil)

        let miss = FuzzyMatcher.matchBest(query: "zzzz", title: "Emoji", aliases: ["em"], subtitle: "Pick")
        #expect(miss == nil)
    }

    @Test("PreparedQuery and PreparedSearchEntry match identically and pass isSubsequence")
    func preparedQueryAndEntry() {
        let entries = [
            PreparedSearchEntry("Reveal in Finder"),
            PreparedSearchEntry("Safari"),
            PreparedSearchEntry("Café Notes"),
        ]
        let qRif = FuzzyMatcher.prepareQuery("rif")
        let qCafe = FuzzyMatcher.prepareQuery("cafe")

        #expect(FuzzyMatcher.isSubsequence(preparedQuery: qRif, in: entries[0]) == true)
        #expect(FuzzyMatcher.isSubsequence(preparedQuery: qRif, in: entries[1]) == false)

        let preparedMatch = FuzzyMatcher.match(preparedQuery: qRif, in: entries[0])
        let stringMatch = FuzzyMatcher.match(query: "rif", in: "Reveal in Finder")
        #expect(preparedMatch == stringMatch)

        let unicodePrepared = FuzzyMatcher.match(preparedQuery: qCafe, in: entries[2])
        let unicodeString = FuzzyMatcher.match(query: "cafe", in: "Café Notes")
        #expect(unicodePrepared == unicodeString)
        #expect(unicodePrepared?.matchedRanges == [MatchedRange(lowerBound: 0, upperBound: 4)])
    }

    @Test("Performance: <1ms average per query across 300 prepared items")
    func performanceSanity() {
        let corpus: [PreparedSearchEntry] = (0..<300).map { i in
            let title = switch i % 5 {
            case 0: "Application Number \(i) Studio Pro"
            case 1: "Reveal in Finder Item \(i)"
            case 2: "System Preferences Helper \(i)"
            case 3: "Document Draft Report \(i).pdf"
            default: "Quick Launcher Utility \(i)"
            }
            return PreparedSearchEntry(title)
        }
        let queries = ["app", "rif", "sys", "doc", "qlu", "pro", "finder", "help"].map(FuzzyMatcher.prepareQuery)

        let clock = ContinuousClock()
        let start = clock.now
        var matchCount = 0
        for query in queries {
            for item in corpus {
                if FuzzyMatcher.match(preparedQuery: query, in: item) != nil {
                    matchCount += 1
                }
            }
        }
        let elapsed = start.duration(to: clock.now)
        let totalMilliseconds = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        let avgPerQueryMs = totalMilliseconds / Double(queries.count)

        #expect(matchCount > 0)
        // Debug builds carry extra Swift bounds/overflow checks; release must stay strictly <1ms.
        #if DEBUG
        let thresholdMs = 5.0
        #else
        let thresholdMs = 1.0
        #endif
        #expect(avgPerQueryMs < thresholdMs, "Average query across 300 items took \(avgPerQueryMs)ms (limit: \(thresholdMs)ms)")
    }

    @Test("ActionRegistry matchActions stays sub-millisecond across 50 actions")
    func actionRegistryPerformance() {
        final class BulkProvider: ActionProvider, Sendable {
            let id = "bulk"
            let list: [FlitAction]
            init(count: Int) {
                list = (0..<count).map { i in
                    FlitAction(
                        id: "act-\(i)",
                        title: "Action Command Number \(i)",
                        aliases: ["cmd\(i)", "quick\(i)"],
                        subtitle: "Utility action \(i)",
                        kind: .custom,
                        icon: .sfSymbol(name: "star"),
                        requiresTarget: false
                    )
                }
            }
            func actions() -> [FlitAction] { list }
            func targets(for action: FlitAction, query: String) async -> [TargetItem] { [] }
            func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback { .success("ok") }
        }

        let registry = ActionRegistry(providers: [BulkProvider(count: 50)])
        let queries = ["act", "cmd2", "quick4", "number", "util", "zzno"]

        let clock = ContinuousClock()
        let start = clock.now
        var totalHits = 0
        for q in queries {
            totalHits += registry.matchActions(query: q).count
        }
        let elapsed = start.duration(to: clock.now)
        let totalMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        let avgMs = totalMs / Double(queries.count)

        #expect(totalHits > 0)
        #if DEBUG
        let thresholdMs = 5.0
        #else
        let thresholdMs = 1.0
        #endif
        #expect(avgMs < thresholdMs, "ActionRegistry.matchActions avg took \(avgMs)ms (limit: \(thresholdMs)ms)")
    }

    @Test("Multi-token matching supports in-order and out-of-order words with merged ranges")
    func multiTokenMatching() {
        let inOrder = FuzzyMatcher.match(query: "sys set", in: "System Settings")
        let outOfOrder = FuzzyMatcher.match(query: "set sys", in: "System Settings")
        let exactMulti = FuzzyMatcher.match(query: "system settings", in: "System Settings")

        #expect(inOrder != nil)
        #expect(outOfOrder != nil)
        #expect(exactMulti != nil)
        #expect(exactMulti!.isExact == true)
        #expect(exactMulti!.score > inOrder!.score)
        #expect(inOrder!.score > outOfOrder!.score)

        let slices = inOrder!.matchedRanges.compactMap { $0.stringIndexRange(in: "System Settings").map { String("System Settings"[$0]) } }
        #expect(slices == ["Sys", "Set"])
    }

    @Test("1-typo Damerau-Levenshtein fallback rescues typos below strict matches in <1ms")
    func typoToleranceAndLatency() {
        let typoWhole = FuzzyMatcher.match(query: "systm", in: "System")
        let typoMulti = FuzzyMatcher.match(query: "system setings", in: "System Settings")
        let typoApp = FuzzyMatcher.match(query: "antigrvity", in: "Antigravity")
        let exact = FuzzyMatcher.match(query: "system", in: "System")
        let tooFar = FuzzyMatcher.match(query: "xqzwp", in: "System")

        #expect(typoWhole != nil)
        #expect(typoMulti != nil)
        #expect(typoApp != nil)
        #expect(exact != nil)
        #expect(tooFar == nil)
        #expect(exact!.score > typoWhole!.score)

        // Latency sanity check across multi-token + typo queries over 300 prepared entries.
        let corpus: [PreparedSearchEntry] = (0..<300).map { i in
            PreparedSearchEntry(i == 42 ? "System Settings" : "Application Tool Utility \(i)")
        }
        let queries = ["sys set", "set sys", "system setings", "systm", "antigrvity", "aplcation"].map(FuzzyMatcher.prepareQuery)

        let clock = ContinuousClock()
        let start = clock.now
        var hits = 0
        for q in queries {
            for entry in corpus where FuzzyMatcher.match(preparedQuery: q, in: entry) != nil {
                hits += 1
            }
        }
        let elapsed = start.duration(to: clock.now)
        let totalMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        let avgMs = totalMs / Double(queries.count)

        #expect(hits > 0)
        #if DEBUG
        let thresholdMs = 15.0
        #else
        let thresholdMs = 1.0
        #endif
        #expect(avgMs < thresholdMs, "Multi-token/typo avg query took \(avgMs)ms (limit: \(thresholdMs)ms)")
    }
}
