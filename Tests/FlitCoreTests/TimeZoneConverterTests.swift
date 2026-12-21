import Foundation
import Testing
@testable import FlitCore

@Suite("TimeZoneConverterProvider")
struct TimeZoneConverterTests {
    // Fixed winter reference instant so DST-aware IANA zones are 100% deterministic.
    private static let fixedNow = Date(timeIntervalSince1970: 1_768_478_400) // 2026-01-15T12:00:00Z
    private static let gmtZone = TimeZone(secondsFromGMT: 0)!

    private func makeProvider(
        localZone: TimeZone = gmtZone,
        copyHandler: (@Sendable (String) async -> Void)? = nil
    ) -> TimeZoneConverterProvider {
        TimeZoneConverterProvider(
            localTimeZoneProvider: { localZone },
            nowProvider: { Self.fixedNow },
            copyHandler: copyHandler
        )
    }

    @Test("Converts fixed abbreviations, half-hour offsets, noon/midnight, numeric offsets, and cities to local time")
    func convertToLocal() {
        let provider = makeProvider()

        let pst = provider.convert("3pm pst")
        #expect(pst?.targetDisplay == "11:00 PM")
        #expect(pst?.dayOffset == 0)

        let est = provider.convert("3:30 pm est")
        #expect(est?.targetDisplay == "8:30 PM")
        #expect(est?.dayOffset == 0)

        let utc24 = provider.convert("14:00 utc")
        #expect(utc24?.targetDisplay == "2:00 PM")
        #expect(utc24?.dayOffset == 0)

        let cet = provider.convert("9am cet")
        #expect(cet?.targetDisplay == "8:00 AM")

        let noonEst = provider.convert("noon est")
        #expect(noonEst?.targetDisplay == "5:00 PM")

        let midnightUtc = provider.convert("midnight utc")
        #expect(midnightUtc?.targetDisplay == "12:00 AM")

        let utcPlus2 = provider.convert("3pm utc+2")
        #expect(utcPlus2?.targetDisplay == "1:00 PM")

        // Half-hour offset: IST is UTC+5:30 -> 10:00 AM IST == 4:30 AM UTC.
        let ist = provider.convert("10am ist")
        #expect(ist?.targetDisplay == "4:30 AM")

        // City names (winter fixed instant: Tokyo = JST +9, NYC = EST -5, London = GMT +0).
        let tokyo = provider.convert("11am tokyo")
        #expect(tokyo?.targetDisplay == "2:00 AM")

        let nyc = provider.convert("2pm nyc")
        #expect(nyc?.targetDisplay == "7:00 PM")

        let london = provider.convert("9am london")
        #expect(london?.targetDisplay == "9:00 AM")
    }

    @Test("Converts between explicit source and target zones with day rollover indicators")
    func explicitTargetAndRollover() {
        let provider = makeProvider()

        // 3pm PST (UTC-8) -> 23:00 UTC -> 8:00 AM JST next day (+1d).
        let pstToJst = provider.convert("3pm pst to jst")
        #expect(pstToJst?.targetDisplay == "8:00 AM")
        #expect(pstToJst?.dayOffset == 1)
        #expect(pstToJst?.formattedDisplay.contains("+1d") == true)

        // 9am London (GMT+0) -> 4:00 AM NYC (EST-5, same day).
        let londonToNyc = provider.convert("9am london in nyc")
        #expect(londonToNyc?.targetDisplay == "4:00 AM")
        #expect(londonToNyc?.dayOffset == 0)

        // 2am JST (UTC+9) -> 5:00 PM UTC previous day (-1d).
        let jstToUtc = provider.convert("2am jst to utc")
        #expect(jstToUtc?.targetDisplay == "5:00 PM")
        #expect(jstToUtc?.dayOffset == -1)
        #expect(jstToUtc?.formattedDisplay.contains("-1d") == true)
    }

    @Test("Supports current time queries (time in / now in)")
    func currentTimeQueries() {
        let provider = makeProvider()

        // fixedNow is 2026-01-15T12:00:00Z -> Tokyo 9:00 PM JST, PST 4:00 AM PST.
        let tokyoNow = provider.convert("time in tokyo")
        #expect(tokyoNow?.isCurrentTimeQuery == true)
        #expect(tokyoNow?.targetDisplay == "9:00 PM")

        let pstNow = provider.convert("now in pst")
        #expect(pstNow?.isCurrentTimeQuery == true)
        #expect(pstNow?.targetDisplay == "4:00 AM")
    }

    @Test("Strictly rejects non-time queries, currency, math, and bare times without zone")
    func rejectsNonTime() {
        let provider = makeProvider()
        for input in ["", "   ", "system settings", "240*12", "100 usd to gbp", "open", "3", "3pm", "10:30", "1Password"] {
            #expect(provider.convert(input) == nil, "Expected nil for '\(input)'")
        }
    }

    @Test("ActionRegistry ranks timeZone #1 and execute invokes copyHandler")
    func registryAndCopyHandler() async throws {
        actor Box {
            var copied: [String] = []
            func add(_ s: String) { copied.append(s) }
            func all() -> [String] { copied }
        }
        let box = Box()
        let provider = makeProvider(copyHandler: { await box.add($0) })
        let registry = ActionRegistry(providers: [provider])

        let matches = registry.matchActions(query: "3pm pst")
        #expect(matches.first?.action.kind == .timeZone)
        #expect(matches.first?.action.requiresTarget == false)

        let feedback = try await registry.execute(action: matches[0].action, target: nil)
        #expect(feedback.kind == .success)
        #expect(feedback.shouldDismiss == true)
        let copied = await box.all()
        #expect(copied.count == 1)
        #expect(copied[0].contains("11:00 PM"))
    }

    @Test("Latency: <0.1ms average per query in release mode")
    func conversionLatency() {
        let provider = makeProvider()
        let queries = [
            "3pm pst",
            "3:30 pm est",
            "14:00 utc",
            "9am cet",
            "noon est",
            "10am ist",
            "3pm pst to jst",
            "time in tokyo",
            "system settings",
            "100 usd to gbp",
        ]

        let clock = ContinuousClock()
        let start = clock.now
        var hits = 0
        for _ in 0..<25 {
            for q in queries where provider.convert(q) != nil {
                hits += 1
            }
        }
        let elapsed = start.duration(to: clock.now)
        let totalMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        let avgMs = totalMs / Double(25 * queries.count)

        #expect(hits == 200)
        #if DEBUG
        let thresholdMs = 1.0
        #else
        let thresholdMs = 0.1
        #endif
        #expect(avgMs < thresholdMs, "TimeZoneConverterProvider avg query took \(avgMs)ms (limit: \(thresholdMs)ms)")
    }

    @Test("Two-stage Time action does not outrank Lock Screen as an instant result")
    func timeActionDoesNotOutrankLockScreen() {
        let tzProvider = TimeZoneConverterProvider(
            localTimeZoneProvider: { TimeZone(identifier: "America/New_York")! },
            nowProvider: { Date(timeIntervalSince1970: 1_766_324_400) }
        )
        let systemProvider = SystemCommandProvider()
        let registry = ActionRegistry(providers: [tzProvider, systemProvider])

        let lockMatches = registry.matchActions(query: "lock")
        #expect(lockMatches.first?.action.id == "system-lock-screen")
        if let lockIdx = lockMatches.firstIndex(where: { $0.action.id == "system-lock-screen" }),
           let timeIdx = lockMatches.firstIndex(where: { $0.action.id == TimeZoneConverterProvider.worldTimeActionID }) {
            #expect(lockIdx < timeIdx)
        }

        let timeMatches = registry.matchActions(query: "time")
        #expect(timeMatches.first?.action.id == TimeZoneConverterProvider.worldTimeActionID)

        let inlineMatches = registry.matchActions(query: "3pm pst")
        #expect(inlineMatches.first?.action.id == TimeZoneConverterProvider.actionID)
    }
}
