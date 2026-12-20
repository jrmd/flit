@preconcurrency import AppKit
import Foundation

/// Evaluated result returned by `CalculatorEngine`.
public struct CalculatorResult: Sendable, Equatable {
    public let value: Double
    /// Human-readable formatted value with thousands separators (e.g. `"2,880"`, `"0.3"`).
    public let formattedDisplay: String
    /// Plain copyable string without thousands separators (e.g. `"2880"`, `"0.3"`).
    public let rawCopyString: String

    public init(value: Double, formattedDisplay: String, rawCopyString: String) {
        self.value = value
        self.formattedDisplay = formattedDisplay
        self.rawCopyString = rawCopyString
    }
}

/// Fast pure-Swift recursive-descent math evaluator (no `NSExpression`).
/// Supports `+ - * / × ÷ % ^ ** ()`, unary `+/-`, comma numbers, percentages
/// (`25% of 400`, `200 + 15%`, `200 - 15%`), implicit multiplication (`2(3+4)`),
/// functions (`sqrt`, `abs`, `round`, `floor`, `ceil`, `sin`, `cos`, `tan`, `log`, `ln`),
/// and constants (`pi`, `e`).
public enum CalculatorEngine {
    /// Evaluates `input` as a genuine math expression.
    /// Returns `nil` for empty text, bare integers/numbers, malformed expressions,
    /// non-math strings (e.g. `"1Password"`), or non-finite results (`NaN`/`inf`).
    public static func evaluate(_ input: String) -> CalculatorResult? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256 else { return nil }

        guard let lexed = tokenize(trimmed) else { return nil }
        guard lexed.hasDigit || (lexed.hasConstant && (lexed.hasOperator || lexed.hasFunction)) else { return nil }
        guard lexed.hasOperator || lexed.hasFunction || lexed.hasParen else { return nil }

        var parser = Parser(tokens: lexed.tokens)
        guard let value = parser.parseExpression(), parser.isAtEnd else { return nil }
        guard value.isFinite else { return nil }

        let cleaned = abs(value) == 0 ? 0 : value
        let raw = formatRaw(cleaned)
        let display = formatDisplay(raw)
        return CalculatorResult(value: cleaned, formattedDisplay: display, rawCopyString: raw)
    }

    // MARK: - Tokens & Lexer

    private enum Token: Equatable {
        case number(Double)
        case identifier(String)
        case plus
        case minus
        case multiply
        case divide
        case percent
        case power
        case leftParen
        case rightParen
        case ofKeyword
    }

    private struct LexResult {
        let tokens: [Token]
        let hasDigit: Bool
        let hasOperator: Bool
        let hasFunction: Bool
        let hasParen: Bool
        let hasConstant: Bool
    }

    private static let supportedFunctions: Set<String> = [
        "sqrt", "abs", "round", "floor", "ceil", "sin", "cos", "tan", "log", "ln"
    ]

    private static let supportedConstants: Set<String> = ["pi", "e"]

    private static func tokenize(_ input: String) -> LexResult? {
        let chars = Array(input)
        let count = chars.count
        var i = 0
        var tokens: [Token] = []
        tokens.reserveCapacity(min(count, 32))

        var hasDigit = false
        var hasOperator = false
        var hasFunction = false
        var hasParen = false
        var hasConstant = false

        while i < count {
            let ch = chars[i]

            if ch.isWhitespace {
                i += 1
                continue
            }

            switch ch {
            case "+":
                tokens.append(.plus)
                hasOperator = true
                i += 1
            case "-", "−":
                tokens.append(.minus)
                hasOperator = true
                i += 1
            case "*", "×":
                if ch == "*", i + 1 < count, chars[i + 1] == "*" {
                    tokens.append(.power)
                    i += 2
                } else {
                    tokens.append(.multiply)
                    i += 1
                }
                hasOperator = true
            case "/", "÷":
                tokens.append(.divide)
                hasOperator = true
                i += 1
            case "%":
                tokens.append(.percent)
                hasOperator = true
                i += 1
            case "^":
                tokens.append(.power)
                hasOperator = true
                i += 1
            case "(":
                tokens.append(.leftParen)
                hasParen = true
                i += 1
            case ")":
                tokens.append(.rightParen)
                hasParen = true
                i += 1
            case "π":
                tokens.append(.identifier("pi"))
                hasConstant = true
                i += 1
            case _ where ch.isASCII && (ch.isNumber || ch == "."):
                let start = i
                var sawDot = false
                var sawDigit = false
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
                        // Allow thousands separators only when followed by exactly 3 ASCII digits.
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

                // Scientific notation (e.g. 1e5, 2.5e-3) — leave bare `e` for Euler's constant (e.g. 2e).
                if sawDigit, i < count, (chars[i] == "e" || chars[i] == "E") {
                    var expIdx = i + 1
                    if expIdx < count, (chars[expIdx] == "+" || chars[expIdx] == "-") {
                        expIdx += 1
                    }
                    if expIdx < count, chars[expIdx].isASCII && chars[expIdx].isNumber {
                        raw.append("e")
                        i += 1
                        if chars[i] == "+" || chars[i] == "-" {
                            raw.append(chars[i])
                            i += 1
                        }
                        while i < count, chars[i].isASCII && chars[i].isNumber {
                            raw.append(chars[i])
                            i += 1
                        }
                    }
                }

                guard sawDigit, i > start, let num = Double(raw) else { return nil }
                hasDigit = true
                tokens.append(.number(num))

            case _ where ch.isASCII && ch.isLetter:
                let start = i
                while i < count, chars[i].isASCII && chars[i].isLetter {
                    i += 1
                }
                let word = String(chars[start..<i]).lowercased()
                if word == "of" {
                    // Only treat `of` as the percentage keyword immediately following `%`.
                    guard tokens.last == .percent else { return nil }
                    tokens.append(.ofKeyword)
                    hasOperator = true
                } else if supportedFunctions.contains(word) {
                    tokens.append(.identifier(word))
                    hasFunction = true
                } else if supportedConstants.contains(word) {
                    tokens.append(.identifier(word))
                    hasConstant = true
                } else {
                    return nil
                }

            default:
                return nil
            }
        }

        guard !tokens.isEmpty else { return nil }
        return LexResult(
            tokens: tokens,
            hasDigit: hasDigit,
            hasOperator: hasOperator,
            hasFunction: hasFunction,
            hasParen: hasParen,
            hasConstant: hasConstant
        )
    }

    // MARK: - Recursive Descent Parser

    private struct Parser {
        let tokens: [Token]
        var index: Int = 0

        var isAtEnd: Bool { index >= tokens.count }

        private func peek(_ offset: Int = 0) -> Token? {
            let idx = index + offset
            guard idx >= 0, idx < tokens.count else { return nil }
            return tokens[idx]
        }

        mutating func advance() -> Token {
            let token = tokens[index]
            index += 1
            return token
        }

        mutating func parseExpression() -> Double? {
            parseAdditive()
        }

        /// Handles `+` / `-` and natural percentage math (`200 + 15%` → `230`, `200 - 15%` → `170`).
        mutating func parseAdditive() -> Double? {
            guard var left = parseMultiplicative() else { return nil }

            while let op = peek(), op == .plus || op == .minus {
                _ = advance()
                let rhsStart = index
                guard let rightTerm = parseMultiplicative() else { return nil }

                // Check if the right operand ended with a standalone postfix `%` (e.g. `200 + 15%`).
                if endsWithStandalonePercent(from: rhsStart, to: index) {
                    let adjustment = left * rightTerm
                    left = (op == .plus) ? (left + adjustment) : (left - adjustment)
                } else {
                    left = (op == .plus) ? (left + rightTerm) : (left - rightTerm)
                }
            }

            return left
        }

        /// Returns true when the slice `from..<to` is simply `<number|constant|(expr)> %`
        /// (as opposed to `25% of 400` or `10 % 3`).
        private func endsWithStandalonePercent(from start: Int, to end: Int) -> Bool {
            guard end > start, tokens[end - 1] == .percent else { return false }
            // Disallow compound multiplicative terms like `2 * 10%` from scaling `left` unexpectedly.
            var depth = 0
            for idx in start..<(end - 1) {
                switch tokens[idx] {
                case .leftParen: depth += 1
                case .rightParen: depth -= 1
                case .multiply where depth == 0,
                     .divide where depth == 0,
                     .ofKeyword where depth == 0:
                    return false
                default:
                    continue
                }
            }
            return true
        }

        /// Handles `*`, `/`, binary modulo `%`, percentage-of (`25% of 400`), and implicit multiplication.
        mutating func parseMultiplicative() -> Double? {
            guard var left = parsePower() else { return nil }

            while let next = peek() {
                switch next {
                case .multiply:
                    _ = advance()
                    guard let right = parsePower() else { return nil }
                    left *= right

                case .divide:
                    _ = advance()
                    guard let right = parsePower(), right != 0 else { return nil }
                    left /= right

                case .ofKeyword:
                    _ = advance()
                    guard let right = parsePower() else { return nil }
                    left *= right

                case .percent:
                    // Binary modulo when `%` is followed by a value starter (e.g. `10 % 3`).
                    guard canStartImplicitPrimary(peek(1)) else { return left }
                    _ = advance()
                    guard let right = parsePower(), right != 0 else { return nil }
                    left = left.truncatingRemainder(dividingBy: right)

                case .leftParen, .identifier:
                    // Implicit multiplication: `2(3+4)`, `(2+3)(4+5)`, `2pi`, `3sqrt(4)`.
                    guard let right = parsePower() else { return nil }
                    left *= right

                default:
                    return left
                }
            }

            return left
        }

        /// Handles right-associative exponentiation (`^`, `**`).
        mutating func parsePower() -> Double? {
            guard let base = parseUnary() else { return nil }
            if peek() == .power {
                _ = advance()
                guard let exponent = parsePower() else { return nil }
                return pow(base, exponent)
            }
            return base
        }

        /// Handles unary `+` / `-`.
        mutating func parseUnary() -> Double? {
            if let op = peek(), op == .plus || op == .minus {
                _ = advance()
                guard let operand = parseUnary() else { return nil }
                return op == .minus ? -operand : operand
            }
            return parsePostfix()
        }

        /// Handles postfix `%` when NOT followed by another value starter (which would be modulo).
        mutating func parsePostfix() -> Double? {
            guard var value = parsePrimary() else { return nil }
            while peek() == .percent {
                // If followed by a value starter, leave `%` for `parseMultiplicative` as modulo.
                if canStartImplicitPrimary(peek(1)) {
                    break
                }
                _ = advance()
                value /= 100.0
            }
            return value
        }

        mutating func parsePrimary() -> Double? {
            guard let token = peek() else { return nil }

            switch token {
            case .number(let num):
                _ = advance()
                return num

            case .identifier(let name):
                _ = advance()
                if name == "pi" {
                    return Double.pi
                } else if name == "e" {
                    return M_E
                }
                // Functions require parenthesized argument (`sqrt(9)`).
                guard peek() == .leftParen else { return nil }
                _ = advance()
                guard let arg = parseExpression(), peek() == .rightParen else { return nil }
                _ = advance()
                return evaluateFunction(name, argument: arg)

            case .leftParen:
                _ = advance()
                guard let value = parseExpression(), peek() == .rightParen else { return nil }
                _ = advance()
                return value

            default:
                return nil
            }
        }

        private func canStartImplicitPrimary(_ token: Token?) -> Bool {
            guard let token else { return false }
            switch token {
            case .number, .identifier, .leftParen:
                return true
            default:
                return false
            }
        }

        private func evaluateFunction(_ name: String, argument x: Double) -> Double? {
            switch name {
            case "sqrt": x >= 0 ? sqrt(x) : nil
            case "abs": abs(x)
            case "round": x.rounded()
            case "floor": floor(x)
            case "ceil": ceil(x)
            case "sin": sin(x)
            case "cos": cos(x)
            case "tan": tan(x)
            case "log": x > 0 ? log10(x) : nil
            case "ln": x > 0 ? log(x) : nil
            default: nil
            }
        }
    }

    // MARK: - Formatting Helpers

    private static func formatRaw(_ value: Double) -> String {
        if value == 0 { return "0" }

        let absValue = abs(value)
        if absValue >= 1e15 || absValue < 1e-9 {
            let sci = String(format: "%.10g", value)
            return normalizeZero(sci)
        }

        // Using 12 significant digits cleanly eliminates IEEE-754 artifacts like 0.1+0.2 = 0.30000000000000004.
        let formatted = String(format: "%.12g", value)
        if formatted.contains("e") || formatted.contains("E") {
            return expandScientificIfSmall(value: value, fallback: formatted)
        }
        return normalizeZero(trimTrailingZeros(formatted))
    }

    private static func expandScientificIfSmall(value: Double, fallback: String) -> String {
        let absValue = abs(value)
        guard absValue >= 1e-9 && absValue < 1e15 else { return fallback }
        let fixed = String(format: "%.10f", value)
        return normalizeZero(trimTrailingZeros(fixed))
    }

    private static func trimTrailingZeros(_ str: String) -> String {
        guard str.contains(".") else { return str }
        var result = str
        while result.last == "0" {
            result.removeLast()
        }
        if result.last == "." {
            result.removeLast()
        }
        return result
    }

    private static func normalizeZero(_ str: String) -> String {
        str == "-0" ? "0" : str
    }

    private static func formatDisplay(_ raw: String) -> String {
        if raw.contains("e") || raw.contains("E") {
            return raw
        }

        let isNegative = raw.hasPrefix("-")
        let unsigned = isNegative ? String(raw.dropFirst()) : raw
        let parts = unsigned.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let intPart = String(parts[0])

        var grouped = ""
        grouped.reserveCapacity(intPart.count + intPart.count / 3)
        for (offset, char) in intPart.enumerated() {
            if offset > 0 && (intPart.count - offset) % 3 == 0 {
                grouped.append(",")
            }
            grouped.append(char)
        }

        let sign = isNegative ? "-" : ""
        if parts.count == 2 {
            return "\(sign)\(grouped).\(parts[1])"
        }
        return "\(sign)\(grouped)"
    }
}

/// Inline calculator provider that surfaces evaluated math results directly in stage 1
/// and copies the plain result string on Return.
public final class CalculatorProvider: ActionProvider, Sendable {
    public static let providerID = "CalculatorProvider"
    public static let actionID = "calculator-result"

    public let id: String = CalculatorProvider.providerID
    private let copyHandler: (@Sendable (String) async -> Void)?

    public init(copyHandler: (@Sendable (String) async -> Void)? = nil) {
        self.copyHandler = copyHandler
    }

    public func actions() -> [FlitAction] {
        []
    }

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        []
    }

    public func directActions(for query: String, limit: Int) -> [ActionMatch] {
        guard limit > 0, let result = CalculatorEngine.evaluate(query) else {
            return []
        }

        let action = FlitAction(
            id: Self.actionID,
            title: "= \(result.formattedDisplay)",
            aliases: [],
            subtitle: "Copy \(result.rawCopyString)",
            kind: .calculator,
            icon: .sfSymbol(name: "equal.square.fill"),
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
                pasteboard.setString("calculator", forType: ClipboardStore.selfWrittenPasteboardType)
            }
        }

        return .success("Copied \(rawText)", shouldDismiss: true)
    }
}
