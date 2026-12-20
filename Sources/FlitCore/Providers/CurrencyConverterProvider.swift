@preconcurrency import AppKit
import Foundation
import os

/// Evaluated result returned by `CurrencyConverterProvider`.
public struct CurrencyConversionResult: Sendable, Equatable {
    public let sourceAmount: Double
    public let sourceCode: String
    public let targetAmount: Double
    public let targetCode: String
    public let rate: Double
    /// Human-readable source string (e.g. `"$100"`, `"100 USD"`, `"£99"`).
    public let formattedSource: String
    /// Human-readable target string (e.g. `"£78.42"`, `"¥15,400"`).
    public let formattedDisplay: String
    /// Plain copyable numeric string without symbols or thousands commas (e.g. `"78.42"`, `"15400"`).
    public let rawCopyString: String
    /// True when the conversion used a live or cached network rate rather than bundled fallback rates.
    public let isLiveRate: Bool

    public init(
        sourceAmount: Double,
        sourceCode: String,
        targetAmount: Double,
        targetCode: String,
        rate: Double,
        formattedSource: String,
        formattedDisplay: String,
        rawCopyString: String,
        isLiveRate: Bool
    ) {
        self.sourceAmount = sourceAmount
        self.sourceCode = sourceCode
        self.targetAmount = targetAmount
        self.targetCode = targetCode
        self.rate = rate
        self.formattedSource = formattedSource
        self.formattedDisplay = formattedDisplay
        self.rawCopyString = rawCopyString
        self.isLiveRate = isLiveRate
    }
}

/// Fast pure-Swift inline currency converter supporting 40+ world currencies, symbols,
/// natural-language aliases (`quid`, `dollars`, `euros`, `yen`, ...), magnitude suffixes
/// (`1.5k`, `2m`), bundled offline fallback rates, and optional 6h-cached live rate refreshes.
public final class CurrencyConverterProvider: ActionProvider, Sendable {
    public static let providerID = "CurrencyConverterProvider"
    public static let actionID = "currency-result"
    public static let defaultCacheTTLSeconds: TimeInterval = 6 * 60 * 60

    public let id: String = CurrencyConverterProvider.providerID
    public let defaultTargetCurrency: String
    public let cacheFileURL: URL?
    public let cacheTTLSeconds: TimeInterval

    private let copyHandler: (@Sendable (String) async -> Void)?
    private let fetchRatesOverride: (@Sendable () async throws -> [String: Double])?
    private let nowProvider: @Sendable () -> Date

    private struct RateSnapshot: Sendable {
        var rates: [String: Double]
        var updatedAt: Date?
        var isLive: Bool
    }

    private struct PersistedCache: Codable, Sendable {
        let updatedAt: Date
        let rates: [String: Double]
    }

    private struct OpenERAPIResponse: Decodable {
        let rates: [String: Double]
    }

    private struct FrankfurterResponse: Decodable {
        let rates: [String: Double]
    }

    private let state: OSAllocatedUnfairLock<RateSnapshot>

    public static func defaultCacheFileURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("Flit", isDirectory: true)
            .appendingPathComponent("currency-rates.json", isDirectory: false)
    }

    /// Bundled USD-based fallback rates (used instantaneously offline and merged with live updates).
    public static let fallbackRates: [String: Double] = [
        "USD": 1.0,
        "EUR": 0.92,
        "GBP": 0.79,
        "JPY": 154.0,
        "CHF": 0.88,
        "CAD": 1.39,
        "AUD": 1.53,
        "NZD": 1.68,
        "HKD": 7.78,
        "SGD": 1.34,
        "CNY": 7.24,
        "KRW": 1390.0,
        "INR": 84.4,
        "MXN": 20.3,
        "BRL": 5.75,
        "SEK": 10.8,
        "NOK": 11.0,
        "DKK": 6.86,
        "PLN": 4.05,
        "CZK": 23.4,
        "HUF": 376.0,
        "RON": 4.58,
        "TRY": 34.4,
        "ZAR": 18.0,
        "RUB": 98.0,
        "ILS": 3.74,
        "AED": 3.6725,
        "SAR": 3.75,
        "THB": 34.5,
        "MYR": 4.46,
        "IDR": 15850.0,
        "PHP": 58.6,
        "VND": 25350.0,
        "TWD": 32.4,
        "ARS": 995.0,
        "CLP": 970.0,
        "COP": 4380.0,
        "EGP": 49.3,
        "NGN": 1650.0,
        "PKR": 278.0,
        "BDT": 119.5,
        "ISK": 138.0,
        "UAH": 41.3
    ]

    private static let zeroDecimalCurrencies: Set<String> = [
        "JPY", "KRW", "VND", "IDR", "CLP", "HUF", "ISK"
    ]

    private static let displayPrefixSymbols: [String: String] = [
        "USD": "$",
        "EUR": "€",
        "GBP": "£",
        "JPY": "¥",
        "CNY": "¥",
        "INR": "₹",
        "KRW": "₩",
        "AUD": "A$",
        "CAD": "C$",
        "NZD": "NZ$",
        "HKD": "HK$",
        "SGD": "S$",
        "MXN": "MX$",
        "TWD": "NT$",
        "BRL": "R$",
        "ILS": "₪",
        "TRY": "₺",
        "THB": "฿",
        "PHP": "₱",
        "VND": "₫",
        "ZAR": "R"
    ]

    /// Ordered longest-first so `A$`/`C$`/`NZ$`/`HK$`/`S$`/`R$` match before `$`/`R`.
    private static let symbolMap: [(symbol: String, code: String)] = [
        ("us$", "USD"), ("au$", "AUD"), ("ca$", "CAD"), ("nz$", "NZD"),
        ("hk$", "HKD"), ("sg$", "SGD"), ("mx$", "MXN"), ("nt$", "TWD"),
        ("chf", "CHF"), ("a$", "AUD"), ("c$", "CAD"), ("s$", "SGD"),
        ("r$", "BRL"), ("zł", "PLN"),
        ("$", "USD"), ("£", "GBP"), ("€", "EUR"), ("¥", "JPY"),
        ("₹", "INR"), ("₩", "KRW"), ("₺", "TRY"), ("₪", "ILS"),
        ("฿", "THB"), ("₱", "PHP"), ("₫", "VND")
    ]

    private static let wordAliases: [String: String] = {
        var map: [String: String] = [:]
        for code in fallbackRates.keys {
            map[code.lowercased()] = code
        }
        let extras: [(String, String)] = [
            ("dollar", "USD"), ("dollars", "USD"), ("buck", "USD"), ("bucks", "USD"),
            ("usdollar", "USD"), ("usdollars", "USD"),
            ("pound", "GBP"), ("pounds", "GBP"), ("quid", "GBP"), ("sterling", "GBP"),
            ("euro", "EUR"), ("euros", "EUR"),
            ("yen", "JPY"),
            ("yuan", "CNY"), ("rmb", "CNY"), ("renminbi", "CNY"),
            ("rupee", "INR"), ("rupees", "INR"),
            ("won", "KRW"),
            ("franc", "CHF"), ("francs", "CHF"),
            ("loonie", "CAD"), ("loonies", "CAD"),
            ("aussie", "AUD"),
            ("kiwi", "NZD"),
            ("krona", "SEK"), ("kronor", "SEK"),
            ("krone", "NOK"), ("kroner", "NOK"),
            ("peso", "MXN"), ("pesos", "MXN"),
            ("real", "BRL"), ("reais", "BRL"),
            ("lira", "TRY"),
            ("zloty", "PLN"),
            ("koruna", "CZK"),
            ("forint", "HUF"),
            ("rand", "ZAR"),
            ("shekel", "ILS"), ("shekels", "ILS"),
            ("baht", "THB"),
            ("ringgit", "MYR"),
            ("rupiah", "IDR"),
            ("dong", "VND"),
            ("dirham", "AED"), ("dirhams", "AED"),
            ("riyal", "SAR"), ("riyals", "SAR"),
            ("ruble", "RUB"), ("rubles", "RUB"),
            ("leu", "RON")
        ]
        for (alias, code) in extras {
            map[alias] = code
        }
        return map
    }()

    private static let connectors: Set<String> = ["to", "in", "as", "into"]

    public init(
        defaultTargetCurrency: String? = nil,
        cacheFileURL: URL? = CurrencyConverterProvider.defaultCacheFileURL(),
        cacheTTLSeconds: TimeInterval = CurrencyConverterProvider.defaultCacheTTLSeconds,
        initialRates: [String: Double]? = nil,
        copyHandler: (@Sendable (String) async -> Void)? = nil,
        fetchRates: (@Sendable () async throws -> [String: Double])? = nil,
        nowProvider: @escaping @Sendable () -> Date = { .now }
    ) {
        let inferredLocaleCode = Locale.current.currency?.identifier.uppercased()
        if let explicit = defaultTargetCurrency?.uppercased(), Self.fallbackRates[explicit] != nil {
            self.defaultTargetCurrency = explicit
        } else if let inferredLocaleCode, Self.fallbackRates[inferredLocaleCode] != nil {
            self.defaultTargetCurrency = inferredLocaleCode
        } else {
            self.defaultTargetCurrency = "USD"
        }

        self.cacheFileURL = cacheFileURL
        self.cacheTTLSeconds = cacheTTLSeconds
        self.copyHandler = copyHandler
        self.fetchRatesOverride = fetchRates
        self.nowProvider = nowProvider

        var merged = Self.fallbackRates
        var updatedAt: Date?
        var isLive = false

        if let initialRates {
            for (k, v) in initialRates where v.isFinite && v > 0 {
                merged[k.uppercased()] = v
            }
            merged["USD"] = 1.0
            updatedAt = nowProvider()
            isLive = true
        } else if let url = cacheFileURL, let cached = Self.loadCache(from: url) {
            for (k, v) in cached.rates where v.isFinite && v > 0 {
                merged[k.uppercased()] = v
            }
            merged["USD"] = 1.0
            updatedAt = cached.updatedAt
            isLive = true
        }

        self.state = OSAllocatedUnfairLock(
            initialState: RateSnapshot(rates: merged, updatedAt: updatedAt, isLive: isLive)
        )
    }

    // MARK: - ActionProvider

    public func actions() -> [FlitAction] {
        []
    }

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        []
    }

    public func directActions(for query: String, limit: Int) -> [ActionMatch] {
        guard limit > 0, let result = convert(query) else { return [] }

        let action = FlitAction(
            id: Self.actionID,
            title: "= \(result.formattedDisplay)",
            aliases: [],
            subtitle: "\(result.formattedSource) → \(result.targetCode) · Copy \(result.rawCopyString)",
            kind: .currency,
            icon: .sfSymbol(name: "dollarsign.arrow.circlepath"),
            requiresTarget: false,
            supportsRichPrototype: nil,
            placeholder: "",
            providerID: id,
            basePriority: 10_000,
            directPayload: .text(result.rawCopyString)
        )

        return [ActionMatch(action: action, score: 10_000, matchedRanges: [], matchedAlias: nil)]
    }

    public func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        let rawText: String
        switch target?.payload ?? action.directPayload {
        case .text(let value):
            rawText = value
        default:
            throw FlitActionError.invalidPayload(expected: "text")
        }

        if let copyHandler {
            await copyHandler(rawText)
        } else {
            await MainActor.run {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(rawText, forType: .string)
                pasteboard.addTypes([ClipboardStore.selfWrittenPasteboardType], owner: nil)
                pasteboard.setString("currency", forType: ClipboardStore.selfWrittenPasteboardType)
            }
        }

        return .success("Copied \(rawText)", shouldDismiss: true)
    }

    // MARK: - Conversion & Rate Refresh

    /// Evaluates `input` as a currency conversion expression in `<0.05ms`.
    /// Returns `nil` for non-currency queries such as `"system settings"`, `"240*12"`, `"open"`, or `"100px"`.
    public func convert(_ input: String) -> CurrencyConversionResult? {
        guard let parsed = parseExpression(input) else { return nil }

        let snapshot = state.withLock { $0 }
        guard let sourcePerUSD = snapshot.rates[parsed.sourceCode], sourcePerUSD > 0,
              let targetPerUSD = snapshot.rates[parsed.targetCode], targetPerUSD > 0 else {
            return nil
        }

        let rate = targetPerUSD / sourcePerUSD
        let targetAmount = parsed.amount * rate
        guard targetAmount.isFinite else { return nil }

        let formattedSource = formatCurrency(amount: parsed.amount, code: parsed.sourceCode, preferCompactIntegers: true)
        let formattedDisplay = formatCurrency(amount: targetAmount, code: parsed.targetCode, preferCompactIntegers: false)
        let rawCopy = formatRaw(amount: targetAmount, code: parsed.targetCode)

        return CurrencyConversionResult(
            sourceAmount: parsed.amount,
            sourceCode: parsed.sourceCode,
            targetAmount: targetAmount,
            targetCode: parsed.targetCode,
            rate: rate,
            formattedSource: formattedSource,
            formattedDisplay: formattedDisplay,
            rawCopyString: rawCopy,
            isLiveRate: snapshot.isLive
        )
    }

    /// Returns whether live/cached rates are currently loaded and fresh relative to `cacheTTLSeconds`.
    public func hasFreshRates() -> Bool {
        let now = nowProvider()
        return state.withLock { snapshot in
            guard snapshot.isLive, let updatedAt = snapshot.updatedAt else { return false }
            return now.timeIntervalSince(updatedAt) < cacheTTLSeconds
        }
    }

    /// Refreshes USD-based exchange rates asynchronously if the cache is missing or expired (6h TTL).
    /// Non-fatal on network errors: keeps existing cached or bundled fallback rates.
    public func refreshRatesIfNeeded(force: Bool = false) async {
        if !force && hasFreshRates() {
            return
        }

        let fetched: [String: Double]
        do {
            if let override = fetchRatesOverride {
                fetched = try await override()
            } else {
                fetched = try await Self.fetchLiveRatesFromNetwork()
            }
        } catch {
            return
        }

        guard !fetched.isEmpty else { return }

        let now = nowProvider()
        let updatedRates: [String: Double] = state.withLock { snapshot in
            var merged = Self.fallbackRates
            for (k, v) in fetched where v.isFinite && v > 0 {
                merged[k.uppercased()] = v
            }
            merged["USD"] = 1.0
            snapshot.rates = merged
            snapshot.updatedAt = now
            snapshot.isLive = true
            return merged
        }

        if let url = cacheFileURL {
            Self.saveCache(PersistedCache(updatedAt: now, rates: updatedRates), to: url)
        }
    }

    // MARK: - Pure-Swift Parser

    private struct ParsedQuery {
        let amount: Double
        let sourceCode: String
        let targetCode: String
    }

    private func parseExpression(_ input: String) -> ParsedQuery? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 96 else { return nil }

        let lower = trimmed.lowercased()
        let chars = Array(lower)
        let count = chars.count
        var i = 0

        func skipWhitespace() {
            while i < count && chars[i].isWhitespace { i += 1 }
        }

        skipWhitespace()
        guard i < count else { return nil }

        // 1. Optional leading currency symbol (e.g. "$50", "£99", "A$120").
        var leadingSymbolCode: String?
        if let match = matchSymbol(in: chars, at: i) {
            leadingSymbolCode = match.code
            i += match.length
            skipWhitespace()
        }

        // 2. Required numeric amount (supports commas, decimal point, and k/m/b suffix).
        guard let amount = parseNumber(in: chars, index: &i), amount >= 0, amount.isFinite else {
            return nil
        }

        skipWhitespace()

        // 3. Optional source currency immediately after number (if no leading symbol, or check trailing symbol).
        var sourceCode = leadingSymbolCode
        var remainderTokens: [String] = []

        if i < count {
            // Handle trailing symbol directly attached or spaced (e.g. "50€", "100$").
            if sourceCode == nil, let sym = matchSymbol(in: chars, at: i) {
                sourceCode = sym.code
                i += sym.length
                skipWhitespace()
            } else if sourceCode == nil, let attached = consumeCurrencyWordPrefix(in: chars, index: &i) {
                // Handles "100usd to jpy" (no space between number and currency code).
                sourceCode = attached
                skipWhitespace()
            }
        }

        // Tokenize the remainder cleanly.
        while i < count {
            skipWhitespace()
            guard i < count else { break }

            // Check arrow connectors: "->", "=>", "=".
            if chars[i] == "-" && i + 1 < count && chars[i + 1] == ">" {
                remainderTokens.append("->")
                i += 2
                continue
            }
            if chars[i] == "=" && i + 1 < count && chars[i + 1] == ">" {
                remainderTokens.append("->")
                i += 2
                continue
            }
            if chars[i] == "=" {
                remainderTokens.append("->")
                i += 1
                continue
            }

            // Check currency symbol as standalone token (e.g. "100 usd to £").
            if let sym = matchSymbol(in: chars, at: i) {
                remainderTokens.append(sym.code.lowercased())
                i += sym.length
                continue
            }

            // Check alphabetic word token.
            if chars[i].isASCII && chars[i].isLetter {
                let start = i
                while i < count && chars[i].isASCII && chars[i].isLetter {
                    i += 1
                }
                remainderTokens.append(String(chars[start..<i]))
                continue
            }

            // Any unexpected punctuation or digit (e.g. "*", "+", "100px", "240*12") rejects cleanly.
            return nil
        }

        // 4. Resolve sourceCode and targetCode from remainderTokens.
        var targetCode: String?
        var tokenIdx = 0

        if sourceCode == nil {
            guard tokenIdx < remainderTokens.count,
                  let resolvedSource = Self.wordAliases[remainderTokens[tokenIdx]] else {
                return nil
            }
            sourceCode = resolvedSource
            tokenIdx += 1
        }

        guard let finalSource = sourceCode else { return nil }

        if tokenIdx == remainderTokens.count {
            // Single-currency shorthand (e.g. "$50", "€120", "50 gbp").
            targetCode = pickDefaultTarget(excluding: finalSource)
        } else {
            let tok = remainderTokens[tokenIdx]
            if tok == "->" || Self.connectors.contains(tok) {
                tokenIdx += 1
                guard tokenIdx < remainderTokens.count,
                      let resolvedTarget = Self.wordAliases[remainderTokens[tokenIdx]],
                      tokenIdx + 1 == remainderTokens.count else {
                    return nil
                }
                targetCode = resolvedTarget
            } else if let resolvedTarget = Self.wordAliases[tok], tokenIdx + 1 == remainderTokens.count {
                // Implicit target with no connector (e.g. "$50 eur", "100 gbp usd").
                targetCode = resolvedTarget
            } else {
                return nil
            }
        }

        guard let finalTarget = targetCode else { return nil }
        return ParsedQuery(amount: amount, sourceCode: finalSource, targetCode: finalTarget)
    }

    private func pickDefaultTarget(excluding source: String) -> String {
        if defaultTargetCurrency != source {
            return defaultTargetCurrency
        }
        return source == "USD" ? "EUR" : "USD"
    }

    private func matchSymbol(in chars: [Character], at index: Int) -> (code: String, length: Int)? {
        let remaining = chars.count - index
        for entry in Self.symbolMap {
            let symChars = Array(entry.symbol)
            guard symChars.count <= remaining else { continue }
            var matched = true
            for j in 0..<symChars.count {
                if chars[index + j] != symChars[j] {
                    matched = false
                    break
                }
            }
            guard matched else { continue }
            // Ensure alphabetic multi-char symbol like "chf" ends on a non-letter boundary.
            if let last = symChars.last, last.isASCII && last.isLetter {
                let afterIdx = index + symChars.count
                if afterIdx < chars.count && chars[afterIdx].isASCII && chars[afterIdx].isLetter {
                    continue
                }
            }
            return (entry.code, symChars.count)
        }
        return nil
    }

    private func parseNumber(in chars: [Character], index i: inout Int) -> Double? {
        let count = chars.count
        let start = i
        var sawDigit = false
        var sawDot = false
        var raw = ""
        raw.reserveCapacity(16)

        while i < count {
            let c = chars[i]
            if c.isASCII && c.isNumber {
                sawDigit = true
                raw.append(c)
                i += 1
            } else if c == "." && !sawDot {
                sawDot = true
                raw.append(c)
                i += 1
            } else if c == "," && !sawDot && sawDigit {
                guard i + 3 < count,
                      chars[i + 1].isASCII && chars[i + 1].isNumber,
                      chars[i + 2].isASCII && chars[i + 2].isNumber,
                      chars[i + 3].isASCII && chars[i + 3].isNumber else {
                    return nil
                }
                i += 1
            } else {
                break
            }
        }

        guard sawDigit, i > start, var value = Double(raw) else { return nil }

        // Optional magnitude suffix (`k`, `m`, `b`) when followed by end-of-word.
        if i < count {
            let suffix = chars[i]
            let nextIsLetter = (i + 1 < count) && chars[i + 1].isASCII && chars[i + 1].isLetter
            if !nextIsLetter {
                switch suffix {
                case "k":
                    value *= 1_000
                    i += 1
                case "m":
                    value *= 1_000_000
                    i += 1
                case "b":
                    value *= 1_000_000_000
                    i += 1
                default:
                    break
                }
            }
        }

        return value
    }

    private func consumeCurrencyWordPrefix(in chars: [Character], index i: inout Int) -> String? {
        let count = chars.count
        guard i < count, chars[i].isASCII && chars[i].isLetter else { return nil }
        let start = i
        while i < count && chars[i].isASCII && chars[i].isLetter {
            i += 1
        }
        let word = String(chars[start..<i])
        if let code = Self.wordAliases[word] {
            return code
        }
        i = start
        return nil
    }

    // MARK: - Formatting Helpers

    private func formatRaw(amount: Double, code: String) -> String {
        if amount == 0 { return "0" }
        let absAmount = abs(amount)
        if Self.zeroDecimalCurrencies.contains(code), absAmount >= 1.0 {
            return String(format: "%.0f", amount.rounded())
        }
        if absAmount >= 0.01 {
            let fixed = String(format: "%.2f", amount)
            return trimTrailingZeros(fixed)
        }
        let fixed = String(format: "%.4f", amount)
        return trimTrailingZeros(fixed)
    }

    private func formatCurrency(amount: Double, code: String, preferCompactIntegers: Bool) -> String {
        let absAmount = abs(amount)
        let isNegative = amount < 0
        let sign = isNegative ? "-" : ""

        let numeric: String
        if Self.zeroDecimalCurrencies.contains(code), absAmount >= 1.0 {
            numeric = addThousandsSeparators(String(format: "%.0f", absAmount.rounded()))
        } else if preferCompactIntegers && abs(absAmount - absAmount.rounded()) < 1e-9 && absAmount < 1e12 {
            numeric = addThousandsSeparators(String(format: "%.0f", absAmount.rounded()))
        } else if absAmount >= 0.01 {
            numeric = addThousandsSeparators(String(format: "%.2f", absAmount))
        } else if absAmount == 0 {
            numeric = "0"
        } else {
            numeric = trimTrailingZeros(String(format: "%.4f", absAmount))
        }

        if let prefix = Self.displayPrefixSymbols[code] {
            return "\(sign)\(prefix)\(numeric)"
        }
        return "\(sign)\(numeric) \(code)"
    }

    private func trimTrailingZeros(_ str: String) -> String {
        guard str.contains(".") else { return str }
        var out = str
        while out.last == "0" { out.removeLast() }
        if out.last == "." { out.removeLast() }
        return out
    }

    private func addThousandsSeparators(_ raw: String) -> String {
        let parts = raw.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let intPart = String(parts[0])
        var grouped = ""
        grouped.reserveCapacity(intPart.count + intPart.count / 3)
        for (offset, char) in intPart.enumerated() {
            if offset > 0 && (intPart.count - offset) % 3 == 0 {
                grouped.append(",")
            }
            grouped.append(char)
        }
        if parts.count == 2 {
            return "\(grouped).\(parts[1])"
        }
        return grouped
    }

    // MARK: - Network & Disk Cache

    private static func fetchLiveRatesFromNetwork() async throws -> [String: Double] {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        // Primary: open.er-api.com
        if let primaryURL = URL(string: "https://open.er-api.com/v6/latest/USD") {
            do {
                let (data, response) = try await session.data(from: primaryURL)
                if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    let decoded = try JSONDecoder().decode(OpenERAPIResponse.self, from: data)
                    if !decoded.rates.isEmpty {
                        return decoded.rates
                    }
                }
            } catch {
                // Fall through to Frankfurter fallback endpoint.
            }
        }

        // Secondary: api.frankfurter.dev
        guard let fallbackURL = URL(string: "https://api.frankfurter.dev/v1/latest?base=USD") else {
            throw URLError(.badURL)
        }
        let (data, response) = try await session.data(from: fallbackURL)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        var rates = try JSONDecoder().decode(FrankfurterResponse.self, from: data).rates
        rates["USD"] = 1.0
        return rates
    }

    private static func loadCache(from url: URL) -> PersistedCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PersistedCache.self, from: data)
    }

    private static func saveCache(_ cache: PersistedCache, to url: URL) {
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(cache)
            try data.write(to: url, options: .atomic)
        } catch {
            // Non-fatal: in-memory rates remain active.
        }
    }
}
