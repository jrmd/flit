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

    public init(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.raw = trimmed
        if trimmed.isEmpty {
            self.isEmpty = true
            self.isASCII = true
            self.asciiRawBytes = []
            self.asciiLowerBytes = []
            self.rawChars = []
            self.foldedChars = []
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
        if preparedQuery.isASCII, candidate.utf8.count >= preparedQuery.asciiLowerBytes.count {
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
                return result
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
    public static func match(preparedQuery query: PreparedQuery, in entry: PreparedSearchEntry) -> FuzzyMatchResult? {
        guard !query.isEmpty else {
            return FuzzyMatchResult(score: 0, matchedRanges: [], matchedOffsets: [], isExact: false, isPrefix: false)
        }
        guard entry.count > 0 else { return nil }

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
