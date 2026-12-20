import Foundation

/// Output of a fuzzy string match, including merged contiguous character-offset ranges
/// for underlining matched characters inside Flit's capsule pill and dropdown rows.
public struct FuzzyMatchResult: Sendable, Equatable {
    public let score: Double
    public let matchedRanges: [MatchedRange]
    public let matchedOffsets: [Int]
    public let isExact: Bool
    public let isPrefix: Bool

    public init(
        score: Double,
        matchedRanges: [MatchedRange],
        matchedOffsets: [Int],
        isExact: Bool,
        isPrefix: Bool
    ) {
        self.score = score
        self.matchedRanges = matchedRanges
        self.matchedOffsets = matchedOffsets
        self.isExact = isExact
        self.isPrefix = isPrefix
    }
}

/// Pre-lowercased search query created once per keystroke and reused across hundreds
/// or thousands of `PreparedSearchEntry` candidates with zero extra allocations.
public struct PreparedQuery: Sendable, Equatable {
    public let raw: String
    public let isEmpty: Bool
    public let isASCII: Bool
    fileprivate let asciiRawBytes: [UInt8]
    fileprivate let asciiLowerBytes: [UInt8]
    fileprivate let rawChars: [Character]
    fileprivate let foldedChars: [String]
    fileprivate let hasMultipleTokens: Bool
    fileprivate let tokens: [PreparedQuery]

    public init(_ query: String) {
        self.init(query, splitTokens: true)
    }

    private init(_ query: String, splitTokens: Bool) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.raw = trimmed
        if trimmed.isEmpty {
            self.isEmpty = true
            self.isASCII = true
            self.asciiRawBytes = []
            self.asciiLowerBytes = []
            self.rawChars = []
            self.foldedChars = []
            self.hasMultipleTokens = false
            self.tokens = []
            return
        }

        self.isEmpty = false
        var allASCII = true
        var rawBytes: [UInt8] = []
        var lowerBytes: [UInt8] = []
        rawBytes.reserveCapacity(trimmed.utf8.count)
        lowerBytes.reserveCapacity(trimmed.utf8.count)

        for byte in trimmed.utf8 {
            if byte < 0x80 {
                rawBytes.append(byte)
                lowerBytes.append(FuzzyMatcher.asciiLower(byte))
            } else {
                allASCII = false
                break
            }
        }

        self.isASCII = allASCII
        if allASCII {
            self.asciiRawBytes = rawBytes
            self.asciiLowerBytes = lowerBytes
            self.rawChars = []
            self.foldedChars = []
        } else {
            self.asciiRawBytes = []
            self.asciiLowerBytes = []
            let chars = Array(trimmed)
            self.rawChars = chars
            self.foldedChars = chars.map(FuzzyMatcher.foldCharacter)
        }

        if splitTokens && trimmed.contains(where: { $0.isWhitespace }) {
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            if parts.count > 1 {
                self.hasMultipleTokens = true
                self.tokens = parts.map { PreparedQuery(String($0), splitTokens: false) }
            } else {
                self.hasMultipleTokens = false
                self.tokens = []
            }
        } else {
            self.hasMultipleTokens = false
            self.tokens = []
        }
    }
}

/// Pre-indexed candidate text holding lowercased ASCII bytes and precomputed word-boundary
/// flags so providers (`AppIndexProvider`, `EmojiCatalog`, `ClipboardStore`, `ActionRegistry`)
/// avoid re-lowercasing or allocating on every keystroke.
public struct PreparedSearchEntry: Sendable, Hashable {
    public let text: String
    public let isASCII: Bool
    public let count: Int
    fileprivate let asciiRawBytes: [UInt8]
    fileprivate let asciiLowerBytes: [UInt8]
    fileprivate let asciiWordBoundaries: [Bool]
    fileprivate let rawChars: [Character]
    fileprivate let foldedChars: [String]
    fileprivate let charWordBoundaries: [Bool]

    public init(_ text: String) {
        self.text = text
        var allASCII = true
        var rawBytes: [UInt8] = []
        var lowerBytes: [UInt8] = []
        rawBytes.reserveCapacity(text.utf8.count)
        lowerBytes.reserveCapacity(text.utf8.count)

        for byte in text.utf8 {
            if byte < 0x80 {
                rawBytes.append(byte)
                lowerBytes.append(FuzzyMatcher.asciiLower(byte))
            } else {
                allASCII = false
                break
            }
        }

        self.isASCII = allASCII
        if allASCII {
            self.count = rawBytes.count
            self.asciiRawBytes = rawBytes
            self.asciiLowerBytes = lowerBytes
            var boundaries = Array(repeating: false, count: rawBytes.count)
            for i in rawBytes.indices {
                boundaries[i] = FuzzyMatcher.isASCIIWordBoundary(at: i, in: rawBytes)
            }
            self.asciiWordBoundaries = boundaries
            self.rawChars = []
            self.foldedChars = []
            self.charWordBoundaries = []
        } else {
            let chars = Array(text)
            self.count = chars.count
            self.asciiRawBytes = []
            self.asciiLowerBytes = []
            self.asciiWordBoundaries = []
            self.rawChars = chars
            self.foldedChars = chars.map(FuzzyMatcher.foldCharacter)
            var boundaries = Array(repeating: false, count: chars.count)
            for i in chars.indices {
                boundaries[i] = FuzzyMatcher.isWordBoundary(at: i, in: chars)
            }
            self.charWordBoundaries = boundaries
        }
    }

    public static func == (lhs: PreparedSearchEntry, rhs: PreparedSearchEntry) -> Bool {
        lhs.text == rhs.text
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(text)
    }
}

/// Fast, deterministic fuzzy matcher tuned for sub-millisecond launcher action and target filtering.
/// Uses a zero-allocation ASCII byte fast path with automatic UTF-8 / diacritic fallback.
public enum FuzzyMatcher {
    private static let separators: Set<Character> = [" ", "-", "_", "/", ".", ":", ",", "(", ")", "[", "]"]

    /// Precomputes a reusable `PreparedQuery` for matching against many `PreparedSearchEntry` values.
    @inline(__always)
    public static func prepareQuery(_ query: String) -> PreparedQuery {
        PreparedQuery(query)
    }

    /// Matches `query` against `candidate`.
    /// - Returns `nil` when `query` is not a subsequence of `candidate`.
    /// - An empty or whitespace-only `query` returns a neutral match with score `0`.
    public static func match(query: String, in candidate: String) -> FuzzyMatchResult? {
        let preparedQuery = PreparedQuery(query)
        guard !preparedQuery.isEmpty else {
            return FuzzyMatchResult(score: 0, matchedRanges: [], matchedOffsets: [], isExact: false, isPrefix: false)
        }
        guard !candidate.isEmpty else { return nil }

        // Direct zero-alloc ASCII fast path when both query and candidate are pure ASCII.
        if preparedQuery.isASCII, !preparedQuery.hasMultipleTokens, candidate.utf8.count >= preparedQuery.asciiLowerBytes.count {
            let isCandASCII = candidate.utf8.allSatisfy { $0 < 0x80 }
            if isCandASCII {
                let result: FuzzyMatchResult? = candidate.utf8.withContiguousStorageIfAvailable { buf in
                    matchASCIIBuffer(
                        qRaw: preparedQuery.asciiRawBytes,
                        qLower: preparedQuery.asciiLowerBytes,
                        cRaw: buf
                    )
                } ?? matchASCIIBytes(
                    qRaw: preparedQuery.asciiRawBytes,
                    qLower: preparedQuery.asciiLowerBytes,
                    cRaw: Array(candidate.utf8)
                )
                if let result { return result }
                // Fall through to typo check when query length >= 4.
                guard preparedQuery.asciiLowerBytes.count >= 4 else { return nil }
            }
        }

        // Unicode / diacritic-insensitive fallback.
        let entry = PreparedSearchEntry(candidate)
        return match(preparedQuery: preparedQuery, in: entry)
    }

    /// Matches a `String` query against a pre-indexed `PreparedSearchEntry`.
    @inline(__always)
    public static func match(query: String, in entry: PreparedSearchEntry) -> FuzzyMatchResult? {
        match(preparedQuery: PreparedQuery(query), in: entry)
    }

    /// Fastest hot-path match: precomputed `PreparedQuery` against pre-indexed `PreparedSearchEntry`.
    /// Supports exact/prefix/word-boundary/subsequence fast paths, multi-token queries
    /// (in-order and out-of-order), and bounded 1-typo fallback for queries of length >= 4.
    public static func match(preparedQuery query: PreparedQuery, in entry: PreparedSearchEntry) -> FuzzyMatchResult? {
        guard !query.isEmpty else {
            return FuzzyMatchResult(score: 0, matchedRanges: [], matchedOffsets: [], isExact: false, isPrefix: false)
        }
        guard entry.count > 0 else { return nil }

        // 1. Try strict single-string exact/prefix/subsequence match first.
        let strictMatch = matchStrict(preparedQuery: query, in: entry)
        if let strictMatch, strictMatch.isExact || strictMatch.isPrefix {
            return strictMatch
        }

        // 2. Multi-token matching (e.g. "sys set", "set sys", "system setings").
        // Prefer the higher score when a multi-token query also happens to be a loose subsequence.
        if query.hasMultipleTokens {
            if let multi = matchMultiToken(tokens: query.tokens, in: entry) {
                if let strictMatch, strictMatch.score >= multi.score {
                    return strictMatch
                }
                return multi
            }
            return strictMatch
        }

        if let strictMatch {
            return strictMatch
        }

        // 3. Bounded 1-typo fallback (only for single-token queries of length >= 4).
        return matchSingleTypo(preparedQuery: query, in: entry)
    }

    private static func matchStrict(preparedQuery query: PreparedQuery, in entry: PreparedSearchEntry) -> FuzzyMatchResult? {
        // Zero-allocation ASCII fast path.
        if query.isASCII && entry.isASCII {
            guard query.asciiLowerBytes.count <= entry.count else { return nil }
            return matchPreparedASCII(
                qRaw: query.asciiRawBytes,
                qLower: query.asciiLowerBytes,
                cRaw: entry.asciiRawBytes,
                cLower: entry.asciiLowerBytes,
                boundaries: entry.asciiWordBoundaries
            )
        }

        // Unicode fallback (also handles ASCII query vs Unicode candidate cleanly).
        let qRaw: [Character]
        let qFolded: [String]
        if query.isASCII {
            qRaw = Array(query.raw)
            qFolded = qRaw.map(foldCharacter)
        } else {
            qRaw = query.rawChars
            qFolded = query.foldedChars
        }

        let cRaw: [Character]
        let cFolded: [String]
        let boundaries: [Bool]
        if entry.isASCII {
            cRaw = Array(entry.text)
            cFolded = cRaw.map(foldCharacter)
            boundaries = entry.asciiWordBoundaries
        } else {
            cRaw = entry.rawChars
            cFolded = entry.foldedChars
            boundaries = entry.charWordBoundaries
        }

        guard qRaw.count <= cRaw.count else { return nil }
        return matchUnicode(
            qRaw: qRaw,
            qFolded: qFolded,
            cRaw: cRaw,
            cFolded: cFolded,
            boundaries: boundaries
        )
    }

    private static func matchMultiToken(tokens: [PreparedQuery], in entry: PreparedSearchEntry) -> FuzzyMatchResult? {
        guard !tokens.isEmpty else { return nil }

        var allOffsets: [Int] = []
        var tokenStarts: [Int] = []
        tokenStarts.reserveCapacity(tokens.count)
        var usedTypo = false
        var boundaryHits = 0
        var prefixHits = 0

        for token in tokens {
            let matchResult: FuzzyMatchResult
            let isTypo: Bool
            if let strict = matchStrict(preparedQuery: token, in: entry) {
                matchResult = strict
                isTypo = false
            } else if let typo = matchSingleTypo(preparedQuery: token, in: entry) {
                matchResult = typo
                isTypo = true
            } else {
                return nil
            }

            if isTypo { usedTypo = true }
            if matchResult.isPrefix || matchResult.isExact { prefixHits += 1 }
            if let first = matchResult.matchedOffsets.first {
                tokenStarts.append(first)
                if entry.isASCII {
                    if first < entry.asciiWordBoundaries.count && entry.asciiWordBoundaries[first] {
                        boundaryHits += 1
                    }
                } else if first < entry.charWordBoundaries.count && entry.charWordBoundaries[first] {
                    boundaryHits += 1
                }
            }
            allOffsets.append(contentsOf: matchResult.matchedOffsets)
        }

        // Determine whether token starting offsets are strictly in-order.
        var inOrder = true
        if tokenStarts.count > 1 {
            for i in 1..<tokenStarts.count {
                if tokenStarts[i] < tokenStarts[i - 1] {
                    inOrder = false
                    break
                }
            }
        }

        // Deduplicate & sort matched offsets for clean range merging.
        allOffsets.sort()
        var uniqueOffsets: [Int] = []
        uniqueOffsets.reserveCapacity(allOffsets.count)
        for offset in allOffsets {
            if uniqueOffsets.last != offset {
                uniqueOffsets.append(offset)
            }
        }

        let lengthPenalty = Double(max(0, entry.count - uniqueOffsets.count)) * 0.55
        let baseScore: Double
        if usedTypo {
            // Keep typo-rescued multi-token matches cleanly below strict matches (target ~220–340).
            baseScore = (inOrder ? 290.0 : 240.0) + Double(boundaryHits * 12) + Double(prefixHits * 8) - lengthPenalty
            return FuzzyMatchResult(
                score: min(340.0, max(180.0, baseScore)),
                matchedRanges: mergeRanges(uniqueOffsets),
                matchedOffsets: uniqueOffsets,
                isExact: false,
                isPrefix: false
            )
        } else if inOrder {
            // In-order word-boundary token matches (target ~600–760).
            baseScore = 620.0 + Double(boundaryHits * 28) + Double(prefixHits * 14) + Double(uniqueOffsets.count * 4) - lengthPenalty
            return FuzzyMatchResult(
                score: min(760.0, max(520.0, baseScore)),
                matchedRanges: mergeRanges(uniqueOffsets),
                matchedOffsets: uniqueOffsets,
                isExact: false,
                isPrefix: false
            )
        } else {
            // Out-of-order token matches (target ~420–560).
            baseScore = 440.0 + Double(boundaryHits * 24) + Double(prefixHits * 12) + Double(uniqueOffsets.count * 3) - lengthPenalty
            return FuzzyMatchResult(
                score: min(560.0, max(380.0, baseScore)),
                matchedRanges: mergeRanges(uniqueOffsets),
                matchedOffsets: uniqueOffsets,
                isExact: false,
                isPrefix: false
            )
        }
    }

    private static func matchSingleTypo(preparedQuery query: PreparedQuery, in entry: PreparedSearchEntry) -> FuzzyMatchResult? {
        if query.isASCII && entry.isASCII {
            let q = query.asciiLowerBytes
            guard q.count >= 4 else { return nil }
            return matchSingleTypoASCII(qLower: q, cLower: entry.asciiLowerBytes, cRaw: entry.asciiRawBytes)
        }

        let qFolded = query.isASCII ? Array(query.raw).map(foldCharacter) : query.foldedChars
        guard qFolded.count >= 4 else { return nil }
        let cFolded = entry.isASCII ? Array(entry.text).map(foldCharacter) : entry.foldedChars
        return matchSingleTypoUnicode(qFolded: qFolded, cFolded: cFolded)
    }

    private static func matchSingleTypoASCII(qLower: [UInt8], cLower: [UInt8], cRaw: [UInt8]) -> FuzzyMatchResult? {
        let qLen = qLower.count
        let cLen = cLower.count
        guard cLen >= 3 else { return nil }

        // 1. Whole-title edit distance <= 1 (e.g. "antigrvity" -> "Antigravity", "system setings" -> "System Settings").
        if abs(qLen - cLen) <= 1, isWithinEditDistance1ASCII(qLower, 0..<qLen, cLower, 0..<cLen) {
            let offsets = Array(0..<cLen)
            let score = min(340.0, max(280.0, 330.0 - Double(abs(cLen - qLen)) * 10.0))
            return FuzzyMatchResult(
                score: score,
                matchedRanges: [MatchedRange(lowerBound: 0, upperBound: cLen)],
                matchedOffsets: offsets,
                isExact: false,
                isPrefix: false
            )
        }

        // 2. Individual word (or prefix of whole title / word) edit distance <= 1 (e.g. "systm" -> "System").
        var wordStart = 0
        var bestRange: Range<Int>?
        var bestScore = -Double.infinity

        var i = 0
        while i <= cLen {
            let isEnd = (i == cLen)
            let isSep = !isEnd && isASCIISeparator(cRaw[i])
            if isEnd || isSep {
                if i > wordStart {
                    let wLen = i - wordStart
                    // Whole word match with 1 typo.
                    if abs(qLen - wLen) <= 1, isWithinEditDistance1ASCII(qLower, 0..<qLen, cLower, wordStart..<i) {
                        let startPenalty = wordStart == 0 ? 0.0 : 25.0
                        let lengthPenalty = Double(max(0, cLen - wLen)) * 0.8
                        let s = min(315.0, max(185.0, 300.0 - startPenalty - lengthPenalty))
                        if s > bestScore {
                            bestScore = s
                            bestRange = wordStart..<i
                        }
                    } else if wLen > qLen + 1 {
                        // Prefix of word with 1 typo (test qLen-1, qLen, qLen+1 lengths).
                        let minP = max(3, qLen - 1)
                        let maxP = min(wLen, qLen + 1)
                        for pLen in minP...maxP {
                            if isWithinEditDistance1ASCII(qLower, 0..<qLen, cLower, wordStart..<(wordStart + pLen)) {
                                let startPenalty = wordStart == 0 ? 0.0 : 28.0
                                let lengthPenalty = Double(max(0, cLen - pLen)) * 0.7
                                let s = min(285.0, max(180.0, 270.0 - startPenalty - lengthPenalty))
                                if s > bestScore {
                                    bestScore = s
                                    bestRange = wordStart..<(wordStart + pLen)
                                }
                                break
                            }
                        }
                    }
                }
                wordStart = i + 1
            }
            i += 1
        }

        if let range = bestRange {
            return FuzzyMatchResult(
                score: bestScore,
                matchedRanges: [MatchedRange(range)],
                matchedOffsets: Array(range),
                isExact: false,
                isPrefix: false
            )
        }
        return nil
    }

    private static func isWithinEditDistance1ASCII(
        _ a: [UInt8], _ aRange: Range<Int>,
        _ b: [UInt8], _ bRange: Range<Int>
    ) -> Bool {
        let lenA = aRange.count
        let lenB = bRange.count
        let diff = abs(lenA - lenB)
        guard diff <= 1 else { return false }

        if diff == 0 {
            var i = 0
            while i < lenA {
                if a[aRange.lowerBound + i] != b[bRange.lowerBound + i] {
                    // Check adjacent transposition (Damerau).
                    if i + 1 < lenA,
                       a[aRange.lowerBound + i] == b[bRange.lowerBound + i + 1],
                       a[aRange.lowerBound + i + 1] == b[bRange.lowerBound + i] {
                        var k = i + 2
                        while k < lenA {
                            if a[aRange.lowerBound + k] != b[bRange.lowerBound + k] { return false }
                            k += 1
                        }
                        return true
                    }
                    // Check single substitution.
                    var k = i + 1
                    while k < lenA {
                        if a[aRange.lowerBound + k] != b[bRange.lowerBound + k] { return false }
                        k += 1
                    }
                    return true
                }
                i += 1
            }
            return true
        }

        // Single insertion or deletion.
        let (shorter, sStart, sLen, longer, lStart, lLen) = lenA < lenB
            ? (a, aRange.lowerBound, lenA, b, bRange.lowerBound, lenB)
            : (b, bRange.lowerBound, lenB, a, aRange.lowerBound, lenA)
        var si = 0
        var li = 0
        var skipped = false
        while si < sLen && li < lLen {
            if shorter[sStart + si] == longer[lStart + li] {
                si += 1
                li += 1
            } else if !skipped {
                skipped = true
                li += 1
            } else {
                return false
            }
        }
        return true
    }

    private static func matchSingleTypoUnicode(qFolded: [String], cFolded: [String]) -> FuzzyMatchResult? {
        let qLen = qFolded.count
        let cLen = cFolded.count
        guard cLen >= 3 else { return nil }

        if abs(qLen - cLen) <= 1, isWithinEditDistance1Unicode(qFolded, 0..<qLen, cFolded, 0..<cLen) {
            return FuzzyMatchResult(
                score: min(340.0, max(280.0, 330.0 - Double(abs(cLen - qLen)) * 10.0)),
                matchedRanges: [MatchedRange(lowerBound: 0, upperBound: cLen)],
                matchedOffsets: Array(0..<cLen),
                isExact: false,
                isPrefix: false
            )
        }

        var wordStart = 0
        var i = 0
        while i <= cLen {
            let isEnd = (i == cLen)
            let isSep = !isEnd && (cFolded[i].count == 1 && separators.contains(cFolded[i].first!))
            if isEnd || isSep {
                if i > wordStart {
                    let wLen = i - wordStart
                    if abs(qLen - wLen) <= 1, isWithinEditDistance1Unicode(qFolded, 0..<qLen, cFolded, wordStart..<i) {
                        let startPenalty = wordStart == 0 ? 0.0 : 25.0
                        let lengthPenalty = Double(max(0, cLen - wLen)) * 0.8
                        return FuzzyMatchResult(
                            score: min(315.0, max(185.0, 300.0 - startPenalty - lengthPenalty)),
                            matchedRanges: [MatchedRange(lowerBound: wordStart, upperBound: i)],
                            matchedOffsets: Array(wordStart..<i),
                            isExact: false,
                            isPrefix: false
                        )
                    }
                }
                wordStart = i + 1
            }
            i += 1
        }
        return nil
    }

    private static func isWithinEditDistance1Unicode(
        _ a: [String], _ aRange: Range<Int>,
        _ b: [String], _ bRange: Range<Int>
    ) -> Bool {
        let lenA = aRange.count
        let lenB = bRange.count
        let diff = abs(lenA - lenB)
        guard diff <= 1 else { return false }

        if diff == 0 {
            var i = 0
            while i < lenA {
                if a[aRange.lowerBound + i] != b[bRange.lowerBound + i] {
                    if i + 1 < lenA,
                       a[aRange.lowerBound + i] == b[bRange.lowerBound + i + 1],
                       a[aRange.lowerBound + i + 1] == b[bRange.lowerBound + i] {
                        var k = i + 2
                        while k < lenA {
                            if a[aRange.lowerBound + k] != b[bRange.lowerBound + k] { return false }
                            k += 1
                        }
                        return true
                    }
                    var k = i + 1
                    while k < lenA {
                        if a[aRange.lowerBound + k] != b[bRange.lowerBound + k] { return false }
                        k += 1
                    }
                    return true
                }
                i += 1
            }
            return true
        }

        let (shorter, sStart, sLen, longer, lStart, lLen) = lenA < lenB
            ? (a, aRange.lowerBound, lenA, b, bRange.lowerBound, lenB)
            : (b, bRange.lowerBound, lenB, a, aRange.lowerBound, lenA)
        var si = 0
        var li = 0
        var skipped = false
        while si < sLen && li < lLen {
            if shorter[sStart + si] == longer[lStart + li] {
                si += 1
                li += 1
            } else if !skipped {
                skipped = true
                li += 1
            } else {
                return false
            }
        }
        return true
    }

    /// Evaluates `query` against a title, optional aliases, and optional subtitle,
    /// returning the highest-scoring match and indicating whether `title` matched.
    public static func matchBest(
        query: String,
        title: String,
        aliases: [String] = [],
        subtitle: String? = nil
    ) -> (result: FuzzyMatchResult, matchedTitle: Bool, matchedAlias: String?)? {
        let preparedQuery = PreparedQuery(query)
        guard !preparedQuery.isEmpty else {
            return (
                result: FuzzyMatchResult(score: 0, matchedRanges: [], matchedOffsets: [], isExact: false, isPrefix: false),
                matchedTitle: true,
                matchedAlias: nil
            )
        }

        var best: (result: FuzzyMatchResult, matchedTitle: Bool, matchedAlias: String?)?

        if let titleMatch = match(preparedQuery: preparedQuery, in: PreparedSearchEntry(title)) {
            best = (titleMatch, true, nil)
        }

        for alias in aliases {
            guard let aliasMatch = match(preparedQuery: preparedQuery, in: PreparedSearchEntry(alias)) else { continue }
            let adjusted = FuzzyMatchResult(
                score: aliasMatch.score - 25,
                matchedRanges: aliasMatch.matchedRanges,
                matchedOffsets: aliasMatch.matchedOffsets,
                isExact: aliasMatch.isExact,
                isPrefix: aliasMatch.isPrefix
            )
            if best == nil || adjusted.score > best!.result.score {
                best = (adjusted, false, alias)
            }
        }

        if let subtitle, !subtitle.isEmpty,
           let subMatch = match(preparedQuery: preparedQuery, in: PreparedSearchEntry(subtitle)) {
            let adjusted = FuzzyMatchResult(
                score: subMatch.score * 0.55 - 80,
                matchedRanges: subMatch.matchedRanges,
                matchedOffsets: subMatch.matchedOffsets,
                isExact: subMatch.isExact,
                isPrefix: subMatch.isPrefix
            )
            if best == nil || adjusted.score > best!.result.score {
                best = (adjusted, false, nil)
            }
        }

        return best
    }

    /// Zero-relowercase overload for providers that pre-index `PreparedSearchEntry` fields.
    public static func matchBest(
        preparedQuery query: PreparedQuery,
        title: PreparedSearchEntry,
        aliases: [PreparedSearchEntry] = [],
        subtitle: PreparedSearchEntry? = nil
    ) -> (result: FuzzyMatchResult, matchedTitle: Bool, matchedAlias: String?)? {
        guard !query.isEmpty else {
            return (
                result: FuzzyMatchResult(score: 0, matchedRanges: [], matchedOffsets: [], isExact: false, isPrefix: false),
                matchedTitle: true,
                matchedAlias: nil
            )
        }

        var best: (result: FuzzyMatchResult, matchedTitle: Bool, matchedAlias: String?)?

        if let titleMatch = match(preparedQuery: query, in: title) {
            best = (titleMatch, true, nil)
        }

        for alias in aliases {
            guard let aliasMatch = match(preparedQuery: query, in: alias) else { continue }
            let adjusted = FuzzyMatchResult(
                score: aliasMatch.score - 25,
                matchedRanges: aliasMatch.matchedRanges,
                matchedOffsets: aliasMatch.matchedOffsets,
                isExact: aliasMatch.isExact,
                isPrefix: aliasMatch.isPrefix
            )
            if best == nil || adjusted.score > best!.result.score {
                best = (adjusted, false, alias.text)
            }
        }

        if let subtitle, subtitle.count > 0,
           let subMatch = match(preparedQuery: query, in: subtitle) {
            let adjusted = FuzzyMatchResult(
                score: subMatch.score * 0.55 - 80,
                matchedRanges: subMatch.matchedRanges,
                matchedOffsets: subMatch.matchedOffsets,
                isExact: subMatch.isExact,
                isPrefix: subMatch.isPrefix
            )
            if best == nil || adjusted.score > best!.result.score {
                best = (adjusted, false, nil)
            }
        }

        return best
    }

    /// Fast boolean subsequence test for callers that want to filter before scoring.
    @inline(__always)
    public static func isSubsequence(preparedQuery query: PreparedQuery, in entry: PreparedSearchEntry) -> Bool {
        guard !query.isEmpty else { return true }
        if query.isASCII && entry.isASCII {
            return asciiSubsequenceCheck(qLower: query.asciiLowerBytes, cLower: entry.asciiLowerBytes)
        }
        return match(preparedQuery: query, in: entry) != nil
    }

    /// Merges sorted character indices into contiguous `MatchedRange` spans.
    public static func mergeRanges(_ offsets: [Int]) -> [MatchedRange] {
        guard let first = offsets.first else { return [] }
        var ranges: [MatchedRange] = []
        var start = first
        var previous = first

        for offset in offsets.dropFirst() {
            if offset == previous + 1 {
                previous = offset
            } else {
                ranges.append(MatchedRange(lowerBound: start, upperBound: previous + 1))
                start = offset
                previous = offset
            }
        }
        ranges.append(MatchedRange(lowerBound: start, upperBound: previous + 1))
        return ranges
    }

    // MARK: - ASCII Fast Path Helpers

    @inline(__always)
    fileprivate static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 65 && byte <= 90) ? (byte + 32) : byte
    }

    @inline(__always)
    fileprivate static func isASCIILower(_ byte: UInt8) -> Bool {
        byte >= 97 && byte <= 122
    }

    @inline(__always)
    fileprivate static func isASCIIUpper(_ byte: UInt8) -> Bool {
        byte >= 65 && byte <= 90
    }

    @inline(__always)
    fileprivate static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= 48 && byte <= 57
    }

    @inline(__always)
    fileprivate static func isASCIILetter(_ byte: UInt8) -> Bool {
        isASCIILower(byte) || isASCIIUpper(byte)
    }

    @inline(__always)
    fileprivate static func isASCIISeparator(_ byte: UInt8) -> Bool {
        switch byte {
        case 32, 45, 95, 47, 46, 58, 44, 40, 41, 91, 93: // space - _ / . : , ( ) [ ]
            true
        default:
            false
        }
    }

    @inline(__always)
    fileprivate static func isASCIIWordBoundary(at index: Int, in bytes: [UInt8]) -> Bool {
        if index == 0 { return true }
        let prev = bytes[index - 1]
        let curr = bytes[index]
        if isASCIISeparator(prev) { return true }
        if isASCIILower(prev) && isASCIIUpper(curr) { return true }
        if isASCIILetter(prev) && isASCIIDigit(curr) { return true }
        if isASCIIDigit(prev) && isASCIILetter(curr) { return true }
        return false
    }

    @inline(__always)
    private static func asciiSubsequenceCheck(qLower: [UInt8], cLower: [UInt8]) -> Bool {
        let qCount = qLower.count
        let cCount = cLower.count
        guard qCount <= cCount else { return false }
        var qi = 0
        var ci = 0
        while qi < qCount && ci < cCount {
            if cLower[ci] == qLower[qi] {
                qi += 1
            }
            ci += 1
        }
        return qi == qCount
    }

    private static func matchASCIIBuffer(
        qRaw: [UInt8],
        qLower: [UInt8],
        cRaw: UnsafeBufferPointer<UInt8>
    ) -> FuzzyMatchResult? {
        let qCount = qLower.count
        let cCount = cRaw.count
        guard qCount <= cCount else { return nil }

        // Reject non-matches in a single zero-allocation linear pass before touching arrays.
        var qi = 0
        var ci = 0
        while qi < qCount && ci < cCount {
            if asciiLower(cRaw[ci]) == qLower[qi] {
                qi += 1
            }
            ci += 1
        }
        guard qi == qCount else { return nil }

        var rawBytes = [UInt8]()
        rawBytes.reserveCapacity(cCount)
        var lowerBytes = [UInt8]()
        lowerBytes.reserveCapacity(cCount)
        for i in 0..<cCount {
            let b = cRaw[i]
            rawBytes.append(b)
            lowerBytes.append(asciiLower(b))
        }
        var boundaries = Array(repeating: false, count: cCount)
        for i in 0..<cCount {
            boundaries[i] = isASCIIWordBoundary(at: i, in: rawBytes)
        }
        return matchPreparedASCII(qRaw: qRaw, qLower: qLower, cRaw: rawBytes, cLower: lowerBytes, boundaries: boundaries)
    }

    private static func matchASCIIBytes(
        qRaw: [UInt8],
        qLower: [UInt8],
        cRaw: [UInt8]
    ) -> FuzzyMatchResult? {
        let cCount = cRaw.count
        guard qLower.count <= cCount else { return nil }
        var lowerBytes = [UInt8]()
        lowerBytes.reserveCapacity(cCount)
        for i in 0..<cCount {
            lowerBytes.append(asciiLower(cRaw[i]))
        }
        guard asciiSubsequenceCheck(qLower: qLower, cLower: lowerBytes) else { return nil }
        var boundaries = Array(repeating: false, count: cCount)
        for i in 0..<cCount {
            boundaries[i] = isASCIIWordBoundary(at: i, in: cRaw)
        }
        return matchPreparedASCII(qRaw: qRaw, qLower: qLower, cRaw: cRaw, cLower: lowerBytes, boundaries: boundaries)
    }

    private static func matchPreparedASCII(
        qRaw: [UInt8],
        qLower: [UInt8],
        cRaw: [UInt8],
        cLower: [UInt8],
        boundaries: [Bool]
    ) -> FuzzyMatchResult? {
        let qCount = qLower.count
        let cCount = cLower.count

        // Ultra-fast rejection check: zero allocations on non-matching candidates.
        guard asciiSubsequenceCheck(qLower: qLower, cLower: cLower) else {
            return nil
        }

        // Fast path 1: exact case-insensitive match.
        if qCount == cCount {
            var exact = true
            for i in 0..<qCount where cLower[i] != qLower[i] {
                exact = false
                break
            }
            if exact {
                let offsets = Array(0..<qCount)
                var caseBonus = 0.0
                for i in 0..<qCount where qRaw[i] == cRaw[i] {
                    caseBonus += 1.5
                }
                return FuzzyMatchResult(
                    score: 1_000 + Double(qCount * 6) + caseBonus,
                    matchedRanges: [MatchedRange(lowerBound: 0, upperBound: qCount)],
                    matchedOffsets: offsets,
                    isExact: true,
                    isPrefix: true
                )
            }
        }

        // Fast path 2: contiguous prefix match.
        var isPrefix = true
        for i in 0..<qCount where cLower[i] != qLower[i] {
            isPrefix = false
            break
        }
        if isPrefix {
            let offsets = Array(0..<qCount)
            let lengthPenalty = Double(cCount - qCount) * 0.6
            var caseBonus = 0.0
            for i in 0..<qCount where qRaw[i] == cRaw[i] {
                caseBonus += 1.5
            }
            return FuzzyMatchResult(
                score: 800 + Double(qCount * 8) - lengthPenalty + caseBonus,
                matchedRanges: [MatchedRange(lowerBound: 0, upperBound: qCount)],
                matchedOffsets: offsets,
                isExact: false,
                isPrefix: true
            )
        }

        // Fast path 3: contiguous word-boundary substring match.
        if let boundaryStart = findContiguousASCII(qLower, in: cLower, requireWordBoundary: true, boundaries: boundaries) {
            let offsets = Array(boundaryStart..<(boundaryStart + qCount))
            let score = scoreASCII(offsets: offsets, qRaw: qRaw, cRaw: cRaw, boundaries: boundaries, baseBonus: 520)
            return FuzzyMatchResult(
                score: score,
                matchedRanges: [MatchedRange(lowerBound: boundaryStart, upperBound: boundaryStart + qCount)],
                matchedOffsets: offsets,
                isExact: false,
                isPrefix: false
            )
        }

        // General subsequence (word-boundary preferred) vs non-boundary contiguous substring.
        let boundarySubseq = matchWordBoundaryPreferredASCII(qLower: qLower, cLower: cLower, boundaries: boundaries)
        let contiguousAny = findContiguousASCII(qLower, in: cLower, requireWordBoundary: false, boundaries: boundaries)
            .map { Array($0..<($0 + qCount)) }

        var bestOffsets: [Int]?
        var bestScore = -Double.infinity

        if let offsets = boundarySubseq {
            let s = scoreASCII(offsets: offsets, qRaw: qRaw, cRaw: cRaw, boundaries: boundaries, baseBonus: 200)
            if s > bestScore {
                bestScore = s
                bestOffsets = offsets
            }
        }

        if let offsets = contiguousAny {
            let s = scoreASCII(offsets: offsets, qRaw: qRaw, cRaw: cRaw, boundaries: boundaries, baseBonus: 320)
            if s > bestScore {
                bestScore = s
                bestOffsets = offsets
            }
        }

        guard let offsets = bestOffsets else { return nil }
        return FuzzyMatchResult(
            score: bestScore,
            matchedRanges: mergeRanges(offsets),
            matchedOffsets: offsets,
            isExact: false,
            isPrefix: false
        )
    }

    private static func findContiguousASCII(
        _ needle: [UInt8],
        in haystack: [UInt8],
        requireWordBoundary: Bool,
        boundaries: [Bool]
    ) -> Int? {
        let nCount = needle.count
        let hCount = haystack.count
        guard nCount <= hCount else { return nil }
        let lastStart = hCount - nCount
        let firstByte = needle[0]
        for start in 0...lastStart {
            if haystack[start] != firstByte { continue }
            if requireWordBoundary && !boundaries[start] { continue }
            var matched = true
            for j in 1..<nCount {
                if haystack[start + j] != needle[j] {
                    matched = false
                    break
                }
            }
            if matched { return start }
        }
        return nil
    }

    private static func matchWordBoundaryPreferredASCII(
        qLower: [UInt8],
        cLower: [UInt8],
        boundaries: [Bool]
    ) -> [Int]? {
        let qCount = qLower.count
        let cCount = cLower.count

        var lastPossible = Array(repeating: -1, count: qCount)
        var qi = qCount - 1
        var ci = cCount - 1
        while qi >= 0 && ci >= 0 {
            if cLower[ci] == qLower[qi] {
                lastPossible[qi] = ci
                qi -= 1
            }
            ci -= 1
        }
        guard qi < 0 else { return nil }

        var offsets: [Int] = []
        offsets.reserveCapacity(qCount)
        var searchStart = 0

        for i in 0..<qCount {
            let maxIndex = lastPossible[i]
            let target = qLower[i]
            var chosen: Int?
            var fallback: Int?
            let prev = offsets.last

            for j in searchStart...maxIndex where cLower[j] == target {
                if fallback == nil {
                    fallback = j
                }
                if let prev, j == prev + 1 {
                    chosen = j
                    break
                }
                if boundaries[j] {
                    chosen = j
                    break
                }
            }

            guard let pick = chosen ?? fallback else { return nil }
            offsets.append(pick)
            searchStart = pick + 1
        }

        return offsets
    }

    private static func scoreASCII(
        offsets: [Int],
        qRaw: [UInt8],
        cRaw: [UInt8],
        boundaries: [Bool],
        baseBonus: Double
    ) -> Double {
        var score = baseBonus
        var consecutiveStreak = 0
        var previousOffset: Int?

        for i in 0..<offsets.count {
            let offset = offsets[i]
            if let prev = previousOffset {
                let gap = offset - prev - 1
                if gap == 0 {
                    consecutiveStreak += 1
                    score += 18.0 + Double(consecutiveStreak * 4)
                } else {
                    consecutiveStreak = 0
                    score -= Double(min(gap, 12)) * 2.5
                }
            } else {
                score -= Double(min(offset, 20)) * 1.8
            }

            if boundaries[offset] {
                score += 22.0
            }

            if qRaw[i] == cRaw[offset] {
                score += 2.0
            }

            previousOffset = offset
        }

        let lengthPenalty = Double(max(0, cRaw.count - qRaw.count)) * 0.55
        score -= lengthPenalty
        return score
    }

    // MARK: - Unicode Fallback Helpers

    fileprivate static func foldCharacter(_ char: Character) -> String {
        String(char).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    fileprivate static func isWordBoundary(at index: Int, in chars: [Character]) -> Bool {
        if index == 0 { return true }
        let prev = chars[index - 1]
        let curr = chars[index]
        if separators.contains(prev) { return true }
        if prev.isLowercase && curr.isUppercase { return true }
        if prev.isLetter && curr.isNumber { return true }
        if prev.isNumber && curr.isLetter { return true }
        return false
    }

    private static func matchUnicode(
        qRaw: [Character],
        qFolded: [String],
        cRaw: [Character],
        cFolded: [String],
        boundaries: [Bool]
    ) -> FuzzyMatchResult? {
        let qCount = qRaw.count
        let cCount = cRaw.count

        // Exact match.
        if qCount == cCount && qFolded == cFolded {
            let offsets = Array(0..<qCount)
            let caseBonus = exactCaseBonus(queryChars: qRaw, candidateChars: cRaw, offsets: offsets)
            return FuzzyMatchResult(
                score: 1_000 + Double(qCount * 6) + caseBonus,
                matchedRanges: [MatchedRange(lowerBound: 0, upperBound: qCount)],
                matchedOffsets: offsets,
                isExact: true,
                isPrefix: true
            )
        }

        // Prefix match.
        if cFolded.starts(with: qFolded) {
            let offsets = Array(0..<qCount)
            let lengthPenalty = Double(cCount - qCount) * 0.6
            let caseBonus = exactCaseBonus(queryChars: qRaw, candidateChars: cRaw, offsets: offsets)
            return FuzzyMatchResult(
                score: 800 + Double(qCount * 8) - lengthPenalty + caseBonus,
                matchedRanges: [MatchedRange(lowerBound: 0, upperBound: qCount)],
                matchedOffsets: offsets,
                isExact: false,
                isPrefix: true
            )
        }

        // Contiguous word-boundary substring match.
        if let boundaryStart = findContiguousUnicode(qFolded, in: cFolded, requireWordBoundary: true, boundaries: boundaries) {
            let offsets = Array(boundaryStart..<(boundaryStart + qCount))
            let score = scoreUnicode(offsets: offsets, qRaw: qRaw, cRaw: cRaw, boundaries: boundaries, baseBonus: 520)
            return FuzzyMatchResult(
                score: score,
                matchedRanges: [MatchedRange(lowerBound: boundaryStart, upperBound: boundaryStart + qCount)],
                matchedOffsets: offsets,
                isExact: false,
                isPrefix: false
            )
        }

        let boundarySubseq = matchWordBoundaryPreferredUnicode(qFolded: qFolded, cFolded: cFolded, boundaries: boundaries)
        let contiguousAny = findContiguousUnicode(qFolded, in: cFolded, requireWordBoundary: false, boundaries: boundaries)
            .map { Array($0..<($0 + qCount)) }

        var bestOffsets: [Int]?
        var bestScore = -Double.infinity

        if let offsets = boundarySubseq {
            let s = scoreUnicode(offsets: offsets, qRaw: qRaw, cRaw: cRaw, boundaries: boundaries, baseBonus: 200)
            if s > bestScore {
                bestScore = s
                bestOffsets = offsets
            }
        }

        if let offsets = contiguousAny {
            let s = scoreUnicode(offsets: offsets, qRaw: qRaw, cRaw: cRaw, boundaries: boundaries, baseBonus: 320)
            if s > bestScore {
                bestScore = s
                bestOffsets = offsets
            }
        }

        guard let offsets = bestOffsets else { return nil }
        return FuzzyMatchResult(
            score: bestScore,
            matchedRanges: mergeRanges(offsets),
            matchedOffsets: offsets,
            isExact: false,
            isPrefix: false
        )
    }

    private static func findContiguousUnicode(
        _ needle: [String],
        in haystack: [String],
        requireWordBoundary: Bool,
        boundaries: [Bool]
    ) -> Int? {
        guard needle.count <= haystack.count else { return nil }
        let lastStart = haystack.count - needle.count
        for start in 0...lastStart {
            if requireWordBoundary && !boundaries[start] { continue }
            var matched = true
            for j in 0..<needle.count {
                if haystack[start + j] != needle[j] {
                    matched = false
                    break
                }
            }
            if matched { return start }
        }
        return nil
    }

    private static func matchWordBoundaryPreferredUnicode(
        qFolded: [String],
        cFolded: [String],
        boundaries: [Bool]
    ) -> [Int]? {
        let qCount = qFolded.count
        let cCount = cFolded.count

        var lastPossible = Array(repeating: -1, count: qCount)
        var qi = qCount - 1
        var ci = cCount - 1
        while qi >= 0 && ci >= 0 {
            if cFolded[ci] == qFolded[qi] {
                lastPossible[qi] = ci
                qi -= 1
            }
            ci -= 1
        }
        guard qi < 0 else { return nil }

        var offsets: [Int] = []
        offsets.reserveCapacity(qCount)
        var searchStart = 0

        for i in 0..<qCount {
            let maxIndex = lastPossible[i]
            let target = qFolded[i]
            var chosen: Int?
            var fallback: Int?
            let prev = offsets.last

            for j in searchStart...maxIndex where cFolded[j] == target {
                if fallback == nil {
                    fallback = j
                }
                if let prev, j == prev + 1 {
                    chosen = j
                    break
                }
                if boundaries[j] {
                    chosen = j
                    break
                }
            }

            guard let pick = chosen ?? fallback else { return nil }
            offsets.append(pick)
            searchStart = pick + 1
        }

        return offsets
    }

    private static func scoreUnicode(
        offsets: [Int],
        qRaw: [Character],
        cRaw: [Character],
        boundaries: [Bool],
        baseBonus: Double
    ) -> Double {
        var score = baseBonus
        var consecutiveStreak = 0
        var previousOffset: Int?

        for (i, offset) in offsets.enumerated() {
            if let prev = previousOffset {
                let gap = offset - prev - 1
                if gap == 0 {
                    consecutiveStreak += 1
                    score += 18.0 + Double(consecutiveStreak * 4)
                } else {
                    consecutiveStreak = 0
                    score -= Double(min(gap, 12)) * 2.5
                }
            } else {
                score -= Double(min(offset, 20)) * 1.8
            }

            if boundaries[offset] {
                score += 22.0
            }

            if i < qRaw.count && offset < cRaw.count && qRaw[i] == cRaw[offset] {
                score += 2.0
            }

            previousOffset = offset
        }

        let lengthPenalty = Double(max(0, cRaw.count - qRaw.count)) * 0.55
        score -= lengthPenalty
        return score
    }

    private static func exactCaseBonus(
        queryChars: [Character],
        candidateChars: [Character],
        offsets: [Int]
    ) -> Double {
        var bonus = 0.0
        for (i, offset) in offsets.enumerated() where i < queryChars.count && offset < candidateChars.count {
            if queryChars[i] == candidateChars[offset] {
                bonus += 1.5
            }
        }
        return bonus
    }
}
