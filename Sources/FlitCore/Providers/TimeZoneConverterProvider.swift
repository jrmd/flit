@preconcurrency import AppKit
import Foundation

/// Evaluated result returned by `TimeZoneConverterProvider`.
public struct TimeZoneConversionResult: Sendable, Equatable {
    public let sourceDisplay: String
    public let targetDisplay: String
    public let targetAbbreviation: String
    public let dayOffset: Int
    public let hourDifferenceText: String
    public let formattedDisplay: String
    public let rawCopyString: String
    public let isCurrentTimeQuery: Bool

    public init(
        sourceDisplay: String,
        targetDisplay: String,
        targetAbbreviation: String,
        dayOffset: Int,
        hourDifferenceText: String,
        formattedDisplay: String,
        rawCopyString: String,
        isCurrentTimeQuery: Bool
    ) {
        self.sourceDisplay = sourceDisplay
        self.targetDisplay = targetDisplay
        self.targetAbbreviation = targetAbbreviation
        self.dayOffset = dayOffset
        self.hourDifferenceText = hourDifferenceText
        self.formattedDisplay = formattedDisplay
        self.rawCopyString = rawCopyString
        self.isCurrentTimeQuery = isCurrentTimeQuery
    }
}

/// Fast pure-Swift offline time and time zone converter supporting fixed abbreviations,
/// DST-aware IANA cities/regions, numeric offsets (`UTC+2`, `GMT-5:30`, `Z`), explicit
/// target zones (`3pm pst to jst`), default local conversion (`3pm pst`), and current
/// time queries (`time in tokyo`, `now in pst`).
public final class TimeZoneConverterProvider: ActionProvider, Sendable {
    public static let providerID = "TimeZoneConverterProvider"
    public static let actionID = "timezone-result"
    public static let worldTimeActionID = "world-time"

    public let id: String = TimeZoneConverterProvider.providerID
    private let localTimeZoneProvider: @Sendable () -> TimeZone
    private let nowProvider: @Sendable () -> Date
    private let copyHandler: (@Sendable (String) async -> Void)?

    public init(
        localTimeZoneProvider: @escaping @Sendable () -> TimeZone = { .current },
        nowProvider: @escaping @Sendable () -> Date = { .now },
        copyHandler: (@Sendable (String) async -> Void)? = nil
    ) {
        self.localTimeZoneProvider = localTimeZoneProvider
        self.nowProvider = nowProvider
        self.copyHandler = copyHandler
    }

    // MARK: - ActionProvider

    public func actions() -> [FlitAction] {
        [
            FlitAction(
                id: Self.worldTimeActionID,
                title: "Time",
                aliases: ["world clock", "clock", "timezone", "tz", "time in"],
                subtitle: "Check live time in any city or country",
                kind: .timeZone,
                icon: .sfSymbol(name: "globe.americas.fill"),
                requiresTarget: true,
                placeholder: "City or country...",
                providerID: id,
                basePriority: 82
            )
        ]
    }

    public func targetsSync(for action: FlitAction, query: String) -> [TargetItem]? {
        guard action.id == Self.worldTimeActionID else { return nil }
        let now = nowProvider()
        let localTZ = localTimeZoneProvider()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let locations = trimmed.isEmpty
            ? WorldLocationCatalog.popularLocations
            : WorldLocationCatalog.search(query: trimmed, limit: 25)

        return locations.map { loc in
            let tz = TimeZone(identifier: loc.timeZoneIdentifier) ?? localTZ
            let formattedTime = format12Hour(date: now, in: tz)
            let dayOffset = calendarDayOffset(of: now, from: localTZ, to: tz)
            let diffText = formatHourDifference(from: localTZ, to: tz, at: now)
            let timeWithRollover = dayOffset == 0
                ? formattedTime
                : (dayOffset > 0 ? "\(formattedTime) (+\(dayOffset)d)" : "\(formattedTime) (\(dayOffset)d)")
            return TargetItem(
                id: "world-time:\(loc.id)",
                title: loc.displayName,
                subtitle: loc.timeZoneIdentifier,
                kindHint: "\(timeWithRollover) · \(diffText)",
                icon: .sfSymbol(name: "clock"),
                payload: .worldLocation(loc)
            )
        }
    }

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        targetsSync(for: action, query: query) ?? []
    }

    public func directActions(for query: String, limit: Int) -> [ActionMatch] {
        guard limit > 0, let result = convert(query) else { return [] }

        let targetLabel = result.isCurrentTimeQuery ? result.targetAbbreviation : "local \(result.targetAbbreviation)"
        let subtitle: String
        if result.isCurrentTimeQuery {
            subtitle = "Now → \(result.targetAbbreviation) · \(result.hourDifferenceText) · Copy \(result.rawCopyString)"
        } else {
            let label = result.targetDisplay.isEmpty ? targetLabel : result.targetAbbreviation
            subtitle = "\(result.sourceDisplay) → \(label) · \(result.hourDifferenceText) · Copy \(result.rawCopyString)"
        }

        let action = FlitAction(
            id: Self.actionID,
            title: "= \(result.formattedDisplay)",
            aliases: [],
            subtitle: subtitle,
            kind: .timeZone,
            icon: .sfSymbol(name: "clock.arrow.2.circlepath"),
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
        let payload = target?.payload ?? action.directPayload
        let copyText: String
        switch payload {
        case .worldLocation(let loc):
            let now = nowProvider()
            let tz = TimeZone(identifier: loc.timeZoneIdentifier) ?? localTimeZoneProvider()
            let formattedTime = format12Hour(date: now, in: tz)
            copyText = "\(loc.city): \(formattedTime)"
        case .text(let value):
            copyText = value
        default:
            throw FlitActionError.invalidPayload(expected: "worldLocation or text")
        }

        if let copyHandler {
            await copyHandler(copyText)
        } else {
            await MainActor.run {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(copyText, forType: .string)
                pasteboard.addTypes([ClipboardStore.selfWrittenPasteboardType], owner: nil)
                pasteboard.setString("timezone", forType: ClipboardStore.selfWrittenPasteboardType)
            }
        }

        return .success("Copied \(copyText)", shouldDismiss: true)
    }

    // MARK: - Conversion Engine

    /// Evaluates `input` as a time zone conversion or current-time query in `<0.05ms`.
    /// Returns `nil` for non-time inputs (`"system settings"`, `"240*12"`, `"100 usd to gbp"`, `"3pm"`, `"3"`).
    public func convert(_ input: String) -> TimeZoneConversionResult? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 96 else { return nil }

        let now = nowProvider()
        let localTZ = localTimeZoneProvider()

        let tokens = trimmed.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count >= 2 else { return nil }

        // 1. Current time queries: "time in <zone>", "now in <zone>", "current time in <zone>".
        if let zoneStart = currentTimeZoneStart(in: tokens) {
            let zoneTokens = Array(tokens[zoneStart...])
            guard let targetSpec = resolveZone(tokens: zoneTokens, range: 0..<zoneTokens.count),
                  let resolvedTarget = resolveTimeZone(targetSpec, referenceDate: now, localTZ: localTZ) else {
                return nil
            }
            let dayOffset = calendarDayOffset(of: now, from: localTZ, to: resolvedTarget.timeZone)
            let targetTimeStr = format12Hour(date: now, in: resolvedTarget.timeZone)
            let display = formatWithRollover(time: targetTimeStr, abbreviation: resolvedTarget.abbreviation, dayOffset: dayOffset)
            let diffText = formatHourDifference(from: localTZ, to: resolvedTarget.timeZone, at: now)

            return TimeZoneConversionResult(
                sourceDisplay: "Now",
                targetDisplay: targetTimeStr,
                targetAbbreviation: resolvedTarget.abbreviation,
                dayOffset: dayOffset,
                hourDifferenceText: diffText,
                formattedDisplay: display,
                rawCopyString: display,
                isCurrentTimeQuery: true
            )
        }

        // 2. Time conversion queries: "<time> <sourceZone> [(to|in|as|->|=>|=) <targetZone>]".
        guard let parsedTime = parseTime(from: tokens) else { return nil }
        var idx = parsedTime.tokensConsumed
        guard idx < tokens.count else { return nil }

        // Try matching a 1- or 2-word source zone (supports "hong kong", "new york", "san francisco", "los angeles").
        guard let sourceMatch = matchZonePrefix(tokens: tokens, startingAt: idx) else {
            return nil
        }
        guard let resolvedSource = resolveTimeZone(sourceMatch.spec, referenceDate: now, localTZ: localTZ) else {
            return nil
        }
        idx += sourceMatch.consumed

        // Determine target zone (default: local time zone).
        let targetSpec: TimeZoneSpec
        if idx == tokens.count {
            targetSpec = .local
        } else {
            let connector = tokens[idx]
            guard Self.connectors.contains(connector) else { return nil }
            idx += 1
            guard idx < tokens.count,
                  let targetMatch = matchZonePrefix(tokens: tokens, startingAt: idx),
                  idx + targetMatch.consumed == tokens.count else {
                return nil
            }
            targetSpec = targetMatch.spec
        }

        guard let targetDate = buildDate(
            hour: parsedTime.hour,
            minute: parsedTime.minute,
            referenceDate: now,
            in: resolvedSource.timeZone
        ) else {
            return nil
        }

        guard let resolvedTarget = resolveTimeZone(targetSpec, referenceDate: targetDate, localTZ: localTZ) else {
            return nil
        }

        let sourceTimeStr = format12Hour(date: targetDate, in: resolvedSource.timeZone)
        let targetTimeStr = format12Hour(date: targetDate, in: resolvedTarget.timeZone)
        let dayOffset = calendarDayOffset(of: targetDate, from: resolvedSource.timeZone, to: resolvedTarget.timeZone)
        let display = formatWithRollover(time: targetTimeStr, abbreviation: resolvedTarget.abbreviation, dayOffset: dayOffset)
        let diffText = formatHourDifference(from: resolvedSource.timeZone, to: resolvedTarget.timeZone, at: targetDate)

        return TimeZoneConversionResult(
            sourceDisplay: "\(sourceTimeStr) \(resolvedSource.abbreviation)",
            targetDisplay: targetTimeStr,
            targetAbbreviation: resolvedTarget.abbreviation,
            dayOffset: dayOffset,
            hourDifferenceText: diffText,
            formattedDisplay: display,
            rawCopyString: display,
            isCurrentTimeQuery: false
        )
    }

    // MARK: - Zone Definitions

    private enum TimeZoneSpec: Sendable {
        case fixed(secondsFromGMT: Int, label: String)
        case iana(identifier: String, fallbackAbbrev: String)
        case local
    }

    private struct ResolvedZone {
        let timeZone: TimeZone
        let abbreviation: String
    }

    private static let connectors: Set<String> = ["to", "in", "as", "into", "->", "=>", "="]

    /// Fixed-offset abbreviations (exact hour/half-hour offsets, never shifted by local DST).
    private static let fixedZoneAliases: [String: (Int, String)] = [
        "pst": (-8 * 3600, "PST"),
        "pdt": (-7 * 3600, "PDT"),
        "est": (-5 * 3600, "EST"),
        "edt": (-4 * 3600, "EDT"),
        "cst": (-6 * 3600, "CST"),
        "cdt": (-5 * 3600, "CDT"),
        "mst": (-7 * 3600, "MST"),
        "mdt": (-6 * 3600, "MDT"),
        "gmt": (0, "GMT"),
        "utc": (0, "UTC"),
        "z": (0, "UTC"),
        "bst": (1 * 3600, "BST"),
        "cet": (1 * 3600, "CET"),
        "cest": (2 * 3600, "CEST"),
        "eet": (2 * 3600, "EET"),
        "eest": (3 * 3600, "EEST"),
        "ist": (5 * 3600 + 30 * 60, "IST"),
        "jst": (9 * 3600, "JST"),
        "kst": (9 * 3600, "KST"),
        "sgt": (8 * 3600, "SGT"),
        "hkt": (8 * 3600, "HKT"),
        "aest": (10 * 3600, "AEST"),
        "aedt": (11 * 3600, "AEDT"),
        "nzst": (12 * 3600, "NZST"),
        "nzdt": (13 * 3600, "NZDT"),
        "brt": (-3 * 3600, "BRT"),
        "gst": (4 * 3600, "GST")
    ]

    /// DST-aware IANA city & region aliases.
    private static let ianaZoneAliases: [String: (String, String)] = [
        "pt": ("America/Los_Angeles", "PT"),
        "pacific": ("America/Los_Angeles", "PT"),
        "sf": ("America/Los_Angeles", "PT"),
        "la": ("America/Los_Angeles", "PT"),
        "san francisco": ("America/Los_Angeles", "PT"),
        "los angeles": ("America/Los_Angeles", "PT"),
        "seattle": ("America/Los_Angeles", "PT"),
        "vancouver": ("America/Vancouver", "PT"),

        "et": ("America/New_York", "ET"),
        "eastern": ("America/New_York", "ET"),
        "nyc": ("America/New_York", "ET"),
        "ny": ("America/New_York", "ET"),
        "new york": ("America/New_York", "ET"),
        "toronto": ("America/Toronto", "ET"),

        "ct": ("America/Chicago", "CT"),
        "central": ("America/Chicago", "CT"),
        "chicago": ("America/Chicago", "CT"),

        "mt": ("America/Denver", "MT"),
        "mountain": ("America/Denver", "MT"),
        "denver": ("America/Denver", "MT"),

        "uk": ("Europe/London", "GMT"),
        "london": ("Europe/London", "GMT"),

        "paris": ("Europe/Paris", "CET"),
        "berlin": ("Europe/Berlin", "CET"),
        "amsterdam": ("Europe/Amsterdam", "CET"),
        "madrid": ("Europe/Madrid", "CET"),
        "rome": ("Europe/Rome", "CET"),

        "dubai": ("Asia/Dubai", "GST"),

        "india": ("Asia/Kolkata", "IST"),
        "mumbai": ("Asia/Kolkata", "IST"),
        "bangalore": ("Asia/Kolkata", "IST"),

        "singapore": ("Asia/Singapore", "SGT"),

        "hk": ("Asia/Hong_Kong", "HKT"),
        "hong kong": ("Asia/Hong_Kong", "HKT"),

        "tokyo": ("Asia/Tokyo", "JST"),
        "japan": ("Asia/Tokyo", "JST"),

        "seoul": ("Asia/Seoul", "KST"),
        "korea": ("Asia/Seoul", "KST"),

        "sydney": ("Australia/Sydney", "AEST"),
        "melbourne": ("Australia/Melbourne", "AEST"),

        "auckland": ("Pacific/Auckland", "NZST")
    ]

    private static let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    // MARK: - Parsing Helpers

    private func currentTimeZoneStart(in tokens: [String]) -> Int? {
        if tokens.count >= 3, (tokens[0] == "time" || tokens[0] == "now"), tokens[1] == "in" {
            return 2
        }
        if tokens.count >= 4, tokens[0] == "current", tokens[1] == "time", tokens[2] == "in" {
            return 3
        }
        return nil
    }

    private struct ParsedTime {
        let hour: Int
        let minute: Int
        let tokensConsumed: Int
    }

    private func parseTime(from tokens: [String]) -> ParsedTime? {
        let first = tokens[0]

        if first == "noon" {
            return ParsedTime(hour: 12, minute: 0, tokensConsumed: 1)
        }
        if first == "midnight" {
            return ParsedTime(hour: 0, minute: 0, tokensConsumed: 1)
        }

        // Case 1: attached meridiem ("3pm", "3:30pm", "8:15am", "12am").
        if first.hasSuffix("am") || first.hasSuffix("pm") {
            let isPM = first.hasSuffix("pm")
            let numPart = String(first.dropLast(2))
            guard let (h, m) = parseHourMinute(numPart, allow24Hour: false) else { return nil }
            let hour24 = to24Hour(hour: h, isPM: isPM)
            return ParsedTime(hour: hour24, minute: m, tokensConsumed: 1)
        }

        // Case 2: separated meridiem ("3 pm", "3:30 pm", "12 am").
        if tokens.count >= 2, (tokens[1] == "am" || tokens[1] == "pm") {
            let isPM = tokens[1] == "pm"
            guard let (h, m) = parseHourMinute(first, allow24Hour: false) else { return nil }
            let hour24 = to24Hour(hour: h, isPM: isPM)
            return ParsedTime(hour: hour24, minute: m, tokensConsumed: 2)
        }

        // Case 3: 24-hour HH:mm ("14:00", "09:05", "18:30"). Require a colon so bare "3" never matches.
        if first.contains(":"), let (h, m) = parseHourMinute(first, allow24Hour: true) {
            return ParsedTime(hour: h, minute: m, tokensConsumed: 1)
        }

        return nil
    }

    private func parseHourMinute(_ text: String, allow24Hour: Bool) -> (Int, Int)? {
        guard !text.isEmpty else { return nil }
        if text.contains(":") {
            let parts = text.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let h = Int(parts[0]), parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
                  let m = Int(parts[1]), parts[1].count == 2, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                  (0...59).contains(m) else {
                return nil
            }
            if allow24Hour {
                guard (0...23).contains(h) else { return nil }
            } else {
                guard (1...12).contains(h) else { return nil }
            }
            return (h, m)
        } else {
            guard text.allSatisfy({ $0.isASCII && $0.isNumber }), let h = Int(text) else { return nil }
            guard (1...12).contains(h) else { return nil }
            return (h, 0)
        }
    }

    private func to24Hour(hour: Int, isPM: Bool) -> Int {
        if isPM {
            return hour == 12 ? 12 : hour + 12
        } else {
            return hour == 12 ? 0 : hour
        }
    }

    private func matchZonePrefix(tokens: [String], startingAt index: Int) -> (spec: TimeZoneSpec, consumed: Int)? {
        // Try 2-word city names first ("hong kong", "new york", "san francisco", "los angeles").
        if index + 1 < tokens.count {
            let twoWord = "\(tokens[index]) \(tokens[index + 1])"
            if let spec = resolveSingleZonePhrase(twoWord) {
                return (spec, 2)
            }
        }
        if let spec = resolveSingleZonePhrase(tokens[index]) {
            return (spec, 1)
        }
        return nil
    }

    private func resolveZone(tokens: [String], range: Range<Int>) -> TimeZoneSpec? {
        guard !range.isEmpty else { return nil }
        let phrase = tokens[range].joined(separator: " ")
        return resolveSingleZonePhrase(phrase)
    }

    private func resolveSingleZonePhrase(_ phrase: String) -> TimeZoneSpec? {
        if phrase == "local" {
            return .local
        }
        if let (offset, label) = Self.fixedZoneAliases[phrase] {
            return .fixed(secondsFromGMT: offset, label: label)
        }
        if let (ianaID, fallback) = Self.ianaZoneAliases[phrase] {
            return .iana(identifier: ianaID, fallbackAbbrev: fallback)
        }
        if let numeric = parseNumericOffset(phrase) {
            return .fixed(secondsFromGMT: numeric.seconds, label: numeric.label)
        }
        return nil
    }

    /// Parses numeric offsets like `utc+2`, `utc-5`, `gmt+5:30`, `gmt-8`, `utc+0`, `gmt+10:30`.
    private func parseNumericOffset(_ text: String) -> (seconds: Int, label: String)? {
        let prefix: String
        let rest: Substring
        if text.hasPrefix("utc") {
            prefix = "UTC"
            rest = text.dropFirst(3)
        } else if text.hasPrefix("gmt") {
            prefix = "GMT"
            rest = text.dropFirst(3)
        } else {
            return nil
        }

        guard let signChar = rest.first, signChar == "+" || signChar == "-" else { return nil }
        let sign = signChar == "+" ? 1 : -1
        let magnitude = rest.dropFirst()
        guard !magnitude.isEmpty else { return nil }

        let hours: Int
        let minutes: Int
        if magnitude.contains(":") {
            let parts = magnitude.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let h = Int(parts[0]), parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
                  let m = Int(parts[1]), parts[1].count == 2, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                  (0...14).contains(h), (0...59).contains(m) else {
                return nil
            }
            hours = h
            minutes = m
        } else {
            guard magnitude.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let h = Int(magnitude), (0...14).contains(h) else {
                return nil
            }
            hours = h
            minutes = 0
        }

        let totalSeconds = sign * (hours * 3600 + minutes * 60)
        guard abs(totalSeconds) <= 14 * 3600 else { return nil }

        let label = minutes == 0
            ? "\(prefix)\(signChar)\(hours)"
            : String(format: "%@%@%d:%02d", prefix, String(signChar), hours, minutes)
        return (totalSeconds, label)
    }

    // MARK: - Date & Formatting Helpers

    private func resolveTimeZone(_ spec: TimeZoneSpec, referenceDate: Date, localTZ: TimeZone) -> ResolvedZone? {
        switch spec {
        case .fixed(let seconds, let label):
            guard let tz = TimeZone(secondsFromGMT: seconds) else { return nil }
            return ResolvedZone(timeZone: tz, abbreviation: label)
        case .iana(let identifier, let fallback):
            guard let tz = TimeZone(identifier: identifier) else { return nil }
            let abbrev = friendlyAbbreviation(for: tz, at: referenceDate, fallback: fallback)
            return ResolvedZone(timeZone: tz, abbreviation: abbrev)
        case .local:
            let abbrev = friendlyAbbreviation(for: localTZ, at: referenceDate, fallback: "LOCAL")
            return ResolvedZone(timeZone: localTZ, abbreviation: abbrev)
        }
    }

    private func friendlyAbbreviation(for tz: TimeZone, at date: Date, fallback: String) -> String {
        guard let raw = tz.abbreviation(for: date), !raw.isEmpty else {
            return fallback
        }
        // Normalize verbose macOS strings like "GMT+00:00" or "GMT+09:00" when a clean fallback exists.
        if raw.hasPrefix("GMT+") || raw.hasPrefix("GMT-") {
            if raw == "GMT+00:00" || raw == "GMT-00:00" { return "GMT" }
            if fallback != "LOCAL" && !fallback.isEmpty {
                return fallback
            }
            // Strip redundant leading zeros (e.g. "GMT+05:30" -> "GMT+5:30").
            let sign = String(raw[raw.index(raw.startIndex, offsetBy: 3)])
            let body = raw.dropFirst(4)
            let parts = body.split(separator: ":")
            if parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) {
                return m == 0 ? "GMT\(sign)\(h)" : String(format: "GMT%@%d:%02d", sign, h, m)
            }
        }
        return raw
    }

    private func buildDate(hour: Int, minute: Int, referenceDate: Date, in sourceTZ: TimeZone) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = sourceTZ
        var comps = cal.dateComponents([.year, .month, .day], from: referenceDate)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        comps.timeZone = sourceTZ
        return cal.date(from: comps)
    }

    private func calendarDayOffset(of date: Date, from sourceTZ: TimeZone, to targetTZ: TimeZone) -> Int {
        var srcCal = Calendar(identifier: .gregorian)
        srcCal.timeZone = sourceTZ
        let srcYMD = srcCal.dateComponents([.year, .month, .day], from: date)

        var tgtCal = Calendar(identifier: .gregorian)
        tgtCal.timeZone = targetTZ
        let tgtYMD = tgtCal.dateComponents([.year, .month, .day], from: date)

        guard let srcMidnight = Self.utcCalendar.date(from: DateComponents(year: srcYMD.year, month: srcYMD.month, day: srcYMD.day)),
              let tgtMidnight = Self.utcCalendar.date(from: DateComponents(year: tgtYMD.year, month: tgtYMD.month, day: tgtYMD.day)) else {
            return 0
        }
        return Self.utcCalendar.dateComponents([.day], from: srcMidnight, to: tgtMidnight).day ?? 0
    }

    private func format12Hour(date: Date, in tz: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let comps = cal.dateComponents([.hour, .minute], from: date)
        let hour24 = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let period = hour24 >= 12 ? "PM" : "AM"
        let hour12 = hour24 == 0 ? 12 : (hour24 > 12 ? hour24 - 12 : hour24)
        return String(format: "%d:%02d %@", hour12, minute, period)
    }

    private func formatWithRollover(time: String, abbreviation: String, dayOffset: Int) -> String {
        if dayOffset > 0 {
            return "\(time) \(abbreviation) (+\(dayOffset)d)"
        } else if dayOffset < 0 {
            return "\(time) \(abbreviation) (\(dayOffset)d)"
        }
        return "\(time) \(abbreviation)"
    }

    private func formatHourDifference(from sourceTZ: TimeZone, to targetTZ: TimeZone, at date: Date) -> String {
        let diffSeconds = targetTZ.secondsFromGMT(for: date) - sourceTZ.secondsFromGMT(for: date)
        if diffSeconds == 0 {
            return "same time"
        }
        let sign = diffSeconds > 0 ? "+" : "-"
        let absSeconds = abs(diffSeconds)
        let hours = absSeconds / 3600
        let minutes = (absSeconds % 3600) / 60
        if minutes == 0 {
            return "\(sign)\(hours)h"
        }
        return "\(sign)\(hours)h\(minutes)m"
    }
}
