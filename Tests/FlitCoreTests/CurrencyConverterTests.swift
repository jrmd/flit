import Foundation
import Testing
@testable import FlitCore

@Suite("CurrencyConverterProvider")
struct CurrencyConverterTests {
    private static let fixedRates: [String: Double] = [
        "USD": 1.0,
        "GBP": 0.78,
        "EUR": 0.92,
        "JPY": 150.0,
    ]

    @Test("Parses explicit pairs, symbols, natural names, multipliers, commas, and single-currency shorthand")
    func parsingAndConversion() {
        let provider = CurrencyConverterProvider(
            defaultTargetCurrency: "GBP",
            cacheFileURL: nil,
            initialRates: Self.fixedRates
        )

        let usdToGbp = provider.convert("100 usd to gbp")
        #expect(usdToGbp?.sourceCode == "USD")
        #expect(usdToGbp?.targetCode == "GBP")
        #expect(usdToGbp?.targetAmount == 78.0)
        #expect(usdToGbp?.rawCopyString == "78")

        let dollarToEur = provider.convert("$50 in eur")
        #expect(dollarToEur?.sourceCode == "USD")
        #expect(dollarToEur?.targetCode == "EUR")
        #expect(dollarToEur?.rawCopyString == "46")

        let poundToUsd = provider.convert("£25 -> usd")
        #expect(poundToUsd?.sourceCode == "GBP")
        #expect(poundToUsd?.targetCode == "USD")
        #expect(abs((poundToUsd?.targetAmount ?? 0) - (25.0 / 0.78)) < 1e-6)

        let compactJpy = provider.convert("100usd to jpy")
        #expect(compactJpy?.sourceCode == "USD")
        #expect(compactJpy?.targetCode == "JPY")
        #expect(compactJpy?.rawCopyString == "15000")

        let commaEur = provider.convert("1,250.50 eur to usd")
        #expect(commaEur?.sourceCode == "EUR")
        #expect(commaEur?.targetCode == "USD")
        #expect(abs((commaEur?.sourceAmount ?? 0) - 1250.50) < 1e-9)

        let kMultiplier = provider.convert("1.5k usd to gbp")
        #expect(kMultiplier?.sourceAmount == 1500.0)
        #expect(kMultiplier?.targetAmount == 1170.0)
        #expect(kMultiplier?.rawCopyString == "1170")

        let quidToDollars = provider.convert("50 quid to dollars")
        #expect(quidToDollars?.sourceCode == "GBP")
        #expect(quidToDollars?.targetCode == "USD")

        // Single-currency shorthand converts to defaultTargetCurrency ("GBP").
        let shorthand = provider.convert("$100")
        #expect(shorthand?.sourceCode == "USD")
        #expect(shorthand?.targetCode == "GBP")
        #expect(shorthand?.rawCopyString == "78")
    }

    @Test("Strictly rejects non-currency strings, math expressions, and units")
    func rejectsNonCurrency() {
        let provider = CurrencyConverterProvider(
            defaultTargetCurrency: "GBP",
            cacheFileURL: nil,
            initialRates: Self.fixedRates
        )

        for input in ["", "   ", "system settings", "240*12", "open", "100px", "42", "hello world", "1Password"] {
            #expect(provider.convert(input) == nil, "Expected nil for '\(input)'")
        }
    }

    @Test("Refreshes via injected fetcher and persists JSON cache to temp directory without network")
    func injectedRatesAndCachePersistence() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flit-currency-tests-\(UUID().uuidString)", isDirectory: true)
        let cacheURL = tempDir.appendingPathComponent("currency-rates.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customRates: [String: Double] = ["USD": 1.0, "GBP": 0.80, "EUR": 0.90]
        let writer = CurrencyConverterProvider(
            defaultTargetCurrency: "GBP",
            cacheFileURL: cacheURL,
            cacheTTLSeconds: 3600,
            fetchRates: { customRates }
        )

        await writer.refreshRatesIfNeeded()
        #expect(writer.hasFreshRates() == true)
        #expect(FileManager.default.fileExists(atPath: cacheURL.path))

        let converted = writer.convert("100 usd to gbp")
        #expect(converted?.rawCopyString == "80")
        #expect(converted?.isLiveRate == true)

        // Fresh instance loads persisted cache from disk without calling fetchRates.
        actor Flag {
            var called = false
            func mark() { called = true }
            func value() -> Bool { called }
        }
        let flag = Flag()
        let reader = CurrencyConverterProvider(
            defaultTargetCurrency: "GBP",
            cacheFileURL: cacheURL,
            cacheTTLSeconds: 3600,
            fetchRates: {
                await flag.mark()
                return ["USD": 1.0, "GBP": 0.50]
            }
        )
        await reader.refreshRatesIfNeeded()
        #expect(await flag.value() == false)
        #expect(reader.convert("100 usd to gbp")?.rawCopyString == "80")
    }

    @Test("ActionRegistry ranks currency #1 and execute invokes copyHandler with raw numeric string")
    func registryAndCopyHandler() async throws {
        actor Box {
            var copied: [String] = []
            func add(_ s: String) { copied.append(s) }
            func all() -> [String] { copied }
        }
        let box = Box()
        let provider = CurrencyConverterProvider(
            defaultTargetCurrency: "GBP",
            cacheFileURL: nil,
            initialRates: Self.fixedRates,
            copyHandler: { await box.add($0) }
        )
        let registry = ActionRegistry(providers: [provider])

        let matches = registry.matchActions(query: "100 usd to gbp")
        #expect(matches.first?.action.kind == .currency)
        #expect(matches.first?.action.requiresTarget == false)

        let feedback = try await registry.execute(action: matches[0].action, target: nil)
        #expect(feedback.kind == .success)
        #expect(feedback.shouldDismiss == true)
        #expect(await box.all() == ["78"])
    }

    @Test("Latency: <0.1ms average per query in release mode")
    func conversionLatency() {
        let provider = CurrencyConverterProvider(
            defaultTargetCurrency: "GBP",
            cacheFileURL: nil,
            initialRates: Self.fixedRates
        )
        let queries = [
            "100 usd to gbp",
            "$50 in eur",
            "£25 -> usd",
            "100usd to jpy",
            "1,250.50 eur to usd",
            "1.5k usd to gbp",
            "50 quid to dollars",
            "$100",
            "system settings",
            "240*12",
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
        #expect(avgMs < thresholdMs, "CurrencyConverterProvider avg query took \(avgMs)ms (limit: \(thresholdMs)ms)")
    }
}
