import Foundation
import Testing
@testable import FlitCore

@Suite("CalculatorProvider")
struct CalculatorProviderTests {
    @Test("Evaluates arithmetic, precedence, parentheses, unary signs, unicode ops, and powers")
    func arithmeticAndPrecedence() {
        #expect(CalculatorEngine.evaluate("2 + 3 * 4")?.value == 14)
        #expect(CalculatorEngine.evaluate("(2 + 3) * 4")?.value == 20)
        #expect(CalculatorEngine.evaluate("240*12")?.formattedDisplay == "2,880")
        #expect(CalculatorEngine.evaluate("240*12")?.rawCopyString == "2880")
        #expect(CalculatorEngine.evaluate("1,200 + 300")?.rawCopyString == "1500")
        #expect(CalculatorEngine.evaluate("12 × 5")?.rawCopyString == "60")
        #expect(CalculatorEngine.evaluate("100 ÷ 4")?.rawCopyString == "25")
        #expect(CalculatorEngine.evaluate("2^10")?.rawCopyString == "1024")
        #expect(CalculatorEngine.evaluate("3 ** 3")?.rawCopyString == "27")
        #expect(CalculatorEngine.evaluate("-5 + 12")?.rawCopyString == "7")
        #expect(CalculatorEngine.evaluate("-(2 + 3)")?.rawCopyString == "-5")
        #expect(CalculatorEngine.evaluate("2(3+4)")?.rawCopyString == "14")
        #expect(CalculatorEngine.evaluate("10 % 3")?.rawCopyString == "1")
    }

    @Test("Evaluates percentages, functions, constants, and cleans floating-point noise")
    func percentagesFunctionsAndFP() {
        #expect(CalculatorEngine.evaluate("25% of 400")?.rawCopyString == "100")
        #expect(CalculatorEngine.evaluate("200 + 15%")?.rawCopyString == "230")
        #expect(CalculatorEngine.evaluate("200 - 15%")?.rawCopyString == "170")
        #expect(CalculatorEngine.evaluate("sqrt(144)")?.rawCopyString == "12")
        #expect(CalculatorEngine.evaluate("abs(-42)")?.rawCopyString == "42")
        #expect(CalculatorEngine.evaluate("round(3.7)")?.rawCopyString == "4")
        #expect(CalculatorEngine.evaluate("floor(3.9)")?.rawCopyString == "3")
        #expect(CalculatorEngine.evaluate("ceil(3.1)")?.rawCopyString == "4")
        #expect(CalculatorEngine.evaluate("0.1 + 0.2")?.rawCopyString == "0.3")
        #expect(CalculatorEngine.evaluate("0.1 + 0.2")?.formattedDisplay == "0.3")

        let piResult = CalculatorEngine.evaluate("2 * pi")
        #expect(piResult != nil)
        #expect(abs((piResult?.value ?? 0) - (2 * Double.pi)) < 1e-9)

        let eResult = CalculatorEngine.evaluate("ln(e)")
        #expect(eResult?.rawCopyString == "1")
    }

    @Test("Rejects bare numbers, non-math strings, empty input, and malformed expressions")
    func rejectsNonMath() {
        let rejected = [
            "",
            "   ",
            "42",
            "2026",
            "1Password",
            "open",
            "Safari",
            "2 +",
            "(2 + 3",
            "1 / 0",
            "sqrt(-4)",
            "hello + world",
        ]
        for input in rejected {
            #expect(CalculatorEngine.evaluate(input) == nil, "Expected nil for '\(input)'")
        }
    }

    @Test("Direct action ranks #1 in ActionRegistry and execute invokes copy handler")
    func providerAndRegistryIntegration() async throws {
        actor Box {
            var copied: [String] = []
            func append(_ s: String) { copied.append(s) }
            func all() -> [String] { copied }
        }
        let box = Box()
        let calc = CalculatorProvider(copyHandler: { await box.append($0) })
        let registry = ActionRegistry(providers: [calc])

        let matches = registry.matchActions(query: "240*12")
        #expect(matches.first?.action.kind == .calculator)
        #expect(matches.first?.action.title == "= 2,880")
        #expect(matches.first?.action.requiresTarget == false)

        let feedback = try await registry.execute(action: matches[0].action, target: nil)
        #expect(feedback.kind == .success)
        #expect(feedback.shouldDismiss == true)
        #expect(await box.all() == ["2880"])
    }

    @Test("Latency: <1ms average per evaluation across complex expressions")
    func evaluationLatency() {
        let expressions = [
            "240*12",
            "(15 + 25) * 3 - 10",
            "25% of 400",
            "200 + 15%",
            "sqrt(144) + 2^8",
            "2(3+4) * 1.5",
            "0.1 + 0.2",
            "sin(0) + cos(0)",
            "ln(e) + log(100)",
            "1Password",
        ]
        let clock = ContinuousClock()
        let start = clock.now
        var hits = 0
        for _ in 0..<20 {
            for expr in expressions {
                if CalculatorEngine.evaluate(expr) != nil {
                    hits += 1
                }
            }
        }
        let elapsed = start.duration(to: clock.now)
        let totalMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
        let avgMs = totalMs / Double(20 * expressions.count)

        #expect(hits == 180)
        #if DEBUG
        let thresholdMs = 1.0
        #else
        let thresholdMs = 0.05
        #endif
        #expect(avgMs < thresholdMs, "CalculatorEngine avg took \(avgMs)ms (limit: \(thresholdMs)ms)")
    }
}
