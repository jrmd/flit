@preconcurrency import AppKit
import Foundation
import JavaScriptCore
import os
import Security

// MARK: - Host Bridge Protocol

/// Abstracts side-effecting macOS host operations invoked by JavaScript plugins
/// so tests can inject deterministic doubles.
public protocol PluginHostBridge: Sendable {
    func openURL(_ url: URL) async throws
    func openFile(_ path: String) async throws
    func revealInFinder(_ path: String) async throws
    func readClipboard() async throws -> String
    func writeClipboard(_ text: String) async throws
    func pasteText(_ text: String) async throws
    func fetch(
        url: URL,
        method: String,
        headers: [String: String],
        body: String?
    ) async throws -> (status: Int, headers: [String: String], body: String)
    func fetch(
        url: URL,
        method: String,
        headers: [String: String],
        body: String?,
        validateRedirect: (@Sendable (URL) throws -> Void)?
    ) async throws -> (status: Int, headers: [String: String], body: String)
    func execLocal(
        executable: String,
        arguments: [String],
        cwd: String?
    ) async throws -> (exitCode: Int32, stdout: String, stderr: String)
    func log(level: String, message: String) async
}

public extension PluginHostBridge {
    func fetch(
        url: URL,
        method: String,
        headers: [String: String],
        body: String?,
        validateRedirect: (@Sendable (URL) throws -> Void)?
    ) async throws -> (status: Int, headers: [String: String], body: String) {
        try await fetch(url: url, method: method, headers: headers, body: body)
    }
}

// MARK: - Default macOS Host Bridge

/// Production macOS implementation of `PluginHostBridge` using `NSWorkspace`,
/// `NSPasteboard`, `URLSession`, `Process`, and `os.Logger`.
public struct DefaultPluginHostBridge: PluginHostBridge, Sendable {
    private static let logger = Logger(subsystem: "com.flit.launcher", category: "PluginJS")
    private static let defaultFetchTimeout: TimeInterval = 15.0
    private let urlSession: URLSession

    public init(urlSession: URLSession = .shared) {
        self.urlSession = urlSession
    }

    public func openURL(_ url: URL) async throws {
        let opened = await MainActor.run {
            NSWorkspace.shared.open(url)
        }
        guard opened else {
            throw JavaScriptPluginError.jsException("Failed to open URL: \(url.absoluteString)")
        }
    }

    public func openFile(_ path: String) async throws {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw JavaScriptPluginError.jsException("File does not exist: \(path)")
        }
        let opened = await MainActor.run {
            NSWorkspace.shared.open(url)
        }
        guard opened else {
            throw JavaScriptPluginError.jsException("Failed to open file: \(path)")
        }
    }

    public func revealInFinder(_ path: String) async throws {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw JavaScriptPluginError.jsException("Path does not exist: \(path)")
        }
        await MainActor.run {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    public func readClipboard() async throws -> String {
        await MainActor.run {
            NSPasteboard.general.string(forType: .string) ?? ""
        }
    }

    public func writeClipboard(_ text: String) async throws {
        await MainActor.run {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            pasteboard.addTypes([ClipboardStore.selfWrittenPasteboardType], owner: nil)
            pasteboard.setString("plugin", forType: ClipboardStore.selfWrittenPasteboardType)
        }
    }

    public func pasteText(_ text: String) async throws {
        let controller = PasteController()
        let feedback = await controller.pasteText(
            text,
            label: nil,
            restoreApp: nil,
            onBeforePaste: {}
        )
        if feedback.kind == .error {
            throw JavaScriptPluginError.jsException(feedback.message)
        }
    }

    public func fetch(
        url: URL,
        method: String,
        headers: [String: String],
        body: String?
    ) async throws -> (status: Int, headers: [String: String], body: String) {
        try await fetch(url: url, method: method, headers: headers, body: body, validateRedirect: nil)
    }

    public func fetch(
        url: URL,
        method: String,
        headers: [String: String],
        body: String?,
        validateRedirect: (@Sendable (URL) throws -> Void)?
    ) async throws -> (status: Int, headers: [String: String], body: String) {
        let maxRedirects = 10
        let sensitiveHeaders: Set<String> = ["authorization", "cookie", "proxy-authorization"]
        let delegate = DisableRedirectsDelegate()

        var currentURL = url
        var currentMethod = method.uppercased()
        var currentHeaders = headers
        var currentBody = body

        for redirectCount in 0...maxRedirects {
            var request = URLRequest(url: currentURL, timeoutInterval: Self.defaultFetchTimeout)
            request.httpMethod = currentMethod
            for (key, value) in currentHeaders {
                request.setValue(value, forHTTPHeaderField: key)
            }
            if let currentBody {
                request.httpBody = currentBody.data(using: .utf8)
            }

            let (data, response) = try await urlSession.data(for: request, delegate: delegate)
            guard let http = response as? HTTPURLResponse else {
                throw JavaScriptPluginError.invalidResponse("Non-HTTP response for \(currentURL.absoluteString)")
            }

            var responseHeaders: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                responseHeaders[String(describing: key).lowercased()] = String(describing: value)
            }

            let isRedirect = (http.statusCode == 301 || http.statusCode == 302 || http.statusCode == 303 || http.statusCode == 307 || http.statusCode == 308)
            if isRedirect, let location = responseHeaders["location"]?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty {
                guard redirectCount < maxRedirects else {
                    throw JavaScriptPluginError.invalidResponse("Too many HTTP redirects.")
                }
                guard let nextURL = URL(string: location, relativeTo: currentURL)?.absoluteURL else {
                    throw PluginCapabilityError.invalidURL(location)
                }
                if let validateRedirect {
                    try validateRedirect(nextURL)
                }

                let isCrossOrigin = currentURL.scheme?.lowercased() != nextURL.scheme?.lowercased()
                    || currentURL.host?.lowercased() != nextURL.host?.lowercased()
                    || currentURL.port != nextURL.port
                if isCrossOrigin {
                    currentHeaders = currentHeaders.filter { !sensitiveHeaders.contains($0.key.lowercased()) }
                }

                if http.statusCode == 303 || ((http.statusCode == 301 || http.statusCode == 302) && currentMethod != "GET" && currentMethod != "HEAD") {
                    currentMethod = "GET"
                    currentBody = nil
                    currentHeaders = currentHeaders.filter { key, _ in
                        let lower = key.lowercased()
                        return lower != "content-length" && lower != "content-type"
                    }
                }

                currentURL = nextURL
                continue
            }

            let bodyString = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            return (status: http.statusCode, headers: responseHeaders, body: bodyString)
        }

        throw JavaScriptPluginError.invalidResponse("Too many HTTP redirects.")
    }

    public func execLocal(
        executable: String,
        arguments: [String],
        cwd: String?
    ) async throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let trimmedExecutable = executable.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedExecutable.isEmpty else {
            throw JavaScriptPluginError.jsException("Executable path cannot be empty.")
        }

        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            if trimmedExecutable.contains("/") {
                let expanded = (trimmedExecutable as NSString).expandingTildeInPath
                process.executableURL = URL(fileURLWithPath: expanded)
                process.arguments = arguments
            } else {
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = [trimmedExecutable] + arguments
            }

            if let cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let expandedCWD = (cwd as NSString).expandingTildeInPath
                process.currentDirectoryURL = URL(fileURLWithPath: expandedCWD, isDirectory: true)
            }

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdoutBuffer = LockedDataBuffer()
            let stderrBuffer = LockedDataBuffer()
            let ioGroup = DispatchGroup()

            let readQueue = DispatchQueue.global(qos: .userInitiated)
            let stdoutHandle = stdoutPipe.fileHandleForReading
            let stderrHandle = stderrPipe.fileHandleForReading

            ioGroup.enter()
            readQueue.async {
                let data = stdoutHandle.readDataToEndOfFile()
                stdoutBuffer.set(data)
                ioGroup.leave()
            }

            ioGroup.enter()
            readQueue.async {
                let data = stderrHandle.readDataToEndOfFile()
                stderrBuffer.set(data)
                ioGroup.leave()
            }

            process.terminationHandler = { proc in
                ioGroup.wait()
                let stdoutText = String(decoding: stdoutBuffer.get(), as: UTF8.self)
                let stderrText = String(decoding: stderrBuffer.get(), as: UTF8.self)
                continuation.resume(returning: (
                    exitCode: proc.terminationStatus,
                    stdout: stdoutText,
                    stderr: stderrText
                ))
            }

            do {
                try process.run()
            } catch {
                // Close write ends so background pipe readers terminate cleanly instead of hanging.
                try? stdoutPipe.fileHandleForWriting.close()
                try? stderrPipe.fileHandleForWriting.close()
                ioGroup.wait()
                continuation.resume(throwing: error)
            }
        }
    }

    public func log(level: String, message: String) async {
        switch level.lowercased() {
        case "error":
            Self.logger.error("\(message, privacy: .public)")
        case "warn", "warning":
            Self.logger.warning("\(message, privacy: .public)")
        default:
            Self.logger.info("\(message, privacy: .public)")
        }
    }
}

private final class DisableRedirectsDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private final class LockedDataBuffer: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: Data())

    func set(_ data: Data) {
        lock.withLock { $0 = data }
    }

    func get() -> Data {
        lock.withLock { $0 }
    }
}

// MARK: - Runtime Errors

/// Errors raised while loading or executing a JavaScript plugin.
public enum JavaScriptPluginError: Error, LocalizedError, Sendable {
    case scriptLoadFailed(String)
    case jsException(String)
    case timeout(seconds: TimeInterval)
    case invalidResponse(String)
    case functionNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .scriptLoadFailed(let detail):
            return "Failed to load plugin script: \(detail)"
        case .jsException(let detail):
            return "Plugin JavaScript error: \(detail)"
        case .timeout(let seconds):
            return String(format: "Plugin execution timed out after %.1fs.", seconds)
        case .invalidResponse(let detail):
            return "Invalid plugin response: \(detail)"
        case .functionNotFound(let name):
            return "Plugin function '\(name)' was not found."
        }
    }
}

// MARK: - JavaScript Plugin Runtime

/// Strictly isolated `JavaScriptCore` actor executing zero-build ES module plugin scripts.
///
/// `JSVirtualMachine`, `JSContext`, and `JSValue` are non-`Sendable` and never leave this actor.
/// Async host capabilities are marshaled through JSON strings and JS Promise callback IDs so
/// Swift tasks always re-enter the actor cleanly.
public actor JavaScriptPluginRuntime {
    private struct ActiveContext {
        let vm: JSVirtualMachine
        let context: JSContext
        let exports: JSValue
        let resolveFn: JSValue
        let rejectFn: JSValue
        let invokeFn: JSValue
        let lastExceptionBox: OSAllocatedUnfairLock<String?>
    }

    private var record: InstalledPluginRecord
    private var scriptSource: String
    private let settingsStore: PluginSettingsStore
    private let cacheStore: PluginCacheStore
    private let hostBridge: any PluginHostBridge
    private let defaultTimeoutSeconds: TimeInterval
    private let protectedWritePaths: [URL]

    private var activeContext: ActiveContext?
    private var nextCallID: UInt64 = 1
    private var pendingCalls: [UInt64: CheckedContinuation<String, Error>] = [:]

    public init(
        record: InstalledPluginRecord,
        scriptSource: String,
        settingsStore: PluginSettingsStore,
        cacheStore: PluginCacheStore,
        hostBridge: any PluginHostBridge = DefaultPluginHostBridge(),
        defaultTimeoutSeconds: TimeInterval = 5.0,
        protectedWritePaths: [URL] = PluginCapabilityGuard.defaultProtectedWritePaths
    ) {
        self.record = record
        self.scriptSource = scriptSource
        self.settingsStore = settingsStore
        self.cacheStore = cacheStore
        self.hostBridge = hostBridge
        self.defaultTimeoutSeconds = max(0.05, defaultTimeoutSeconds)
        self.protectedWritePaths = protectedWritePaths
    }

    // MARK: - Public Lifecycle & Entrypoints

    public func updateRecord(_ record: InstalledPluginRecord) {
        self.record = record
    }

    public func reload(scriptSource: String) {
        self.scriptSource = scriptSource
        failAllPendingCalls(with: JavaScriptPluginError.scriptLoadFailed("Plugin was reloaded."))
        self.activeContext = nil
    }

    /// Calls the plugin's exported `items(stepId, query, ctx)` function.
    ///
    /// Accepts either a plain array `[...]` of `PluginListItemDTO` objects or a full
    /// `PluginStepResponse` object (`{ view, showPreview, items, detail, form, message }`).
    public func callItems(
        stepID: String,
        query: String,
        contextData: [String: String] = [:]
    ) async throws -> PluginStepResponse {
        let settings = settingsStore.allValues(for: record.manifest)
        let ctxObject: [String: Any] = [
            "pluginId": record.id,
            "settings": settings,
            "query": query,
            "data": contextData
        ]
        let argsJSON = try encodeJSONArray([stepID, query, ctxObject])
        let rawJSON = try await invokeExportedFunction(name: "items", argumentsJSON: argsJSON)
        return try Self.decodeStepResponse(from: rawJSON)
    }

    /// Calls the plugin's exported `run(stepId, item, ctx)` function.
    ///
    /// Accepts `undefined`/`null`, a plain string message, or a full `PluginExecutionResult` object.
    public func callRun(
        stepID: String,
        item: PluginItemPayload?,
        query: String,
        formValues: [String: String]? = nil,
        contextData: [String: String] = [:]
    ) async throws -> PluginExecutionResult {
        let settings = settingsStore.allValues(for: record.manifest)
        var ctxObject: [String: Any] = [
            "pluginId": record.id,
            "settings": settings,
            "query": query,
            "data": contextData
        ]
        if let formValues {
            ctxObject["formValues"] = formValues
        } else {
            ctxObject["formValues"] = NSNull()
        }

        let itemObject: Any
        if let item {
            itemObject = Self.encodeItemPayloadForJS(item)
        } else {
            itemObject = NSNull()
        }

        let argsJSON = try encodeJSONArray([stepID, itemObject, ctxObject])
        let rawJSON = try await invokeExportedFunction(name: "run", argumentsJSON: argsJSON)
        return try Self.decodeExecutionResult(from: rawJSON)
    }

    // MARK: - Zero-Build ESM Normalization

    /// Rewrites common ES module export syntax into a classic-script IIFE returning
    /// an exports object so JavaScriptCore can evaluate zero-build `.js` plugins directly.
    public static func normalizeESModule(_ source: String) -> String {
        var result = ""
        result.reserveCapacity(source.count + 512)

        var exportedPairs: [(exportName: String, localName: String)] = []
        var sawDefaultExport = false
        var sawAnyExport = false

        enum ScanState {
            case code
            case singleQuote
            case doubleQuote
            case templateLiteral
            case lineComment
            case blockComment
            case regexLiteral
        }

        let regexKeywords: Set<String> = [
            "return", "throw", "case", "delete", "void", "typeof",
            "yield", "await", "in", "instanceof", "new", "of", "else", "do"
        ]

        var state: ScanState = .code
        var atLineStart = true
        var canStartRegex = true
        var regexInCharClass = false
        var templateBraceStack: [Int] = []
        var currentWord = ""
        var idx = source.startIndex

        func flushWord() {
            guard !currentWord.isEmpty else { return }
            canStartRegex = regexKeywords.contains(currentWord)
            currentWord.removeAll(keepingCapacity: true)
        }

        func isIdentStart(_ c: Character) -> Bool {
            c.isLetter || c == "_" || c == "$"
        }

        func isIdentPart(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "_" || c == "$"
        }

        func peek(_ offset: Int, from pos: String.Index) -> Character? {
            var cursor = pos
            for _ in 0..<offset {
                guard cursor < source.endIndex else { return nil }
                cursor = source.index(after: cursor)
            }
            return cursor < source.endIndex ? source[cursor] : nil
        }

        func readLine(from pos: String.Index) -> (line: Substring, end: String.Index) {
            var cursor = pos
            while cursor < source.endIndex && source[cursor] != "\n" && source[cursor] != "\r" {
                cursor = source.index(after: cursor)
            }
            return (source[pos..<cursor], cursor)
        }

        while idx < source.endIndex {
            let ch = source[idx]

            switch state {
            case .lineComment:
                result.append(ch)
                if ch == "\n" || ch == "\r" {
                    state = .code
                    atLineStart = true
                }
                idx = source.index(after: idx)

            case .blockComment:
                if ch == "*" && peek(1, from: idx) == "/" {
                    result.append("*/")
                    idx = source.index(idx, offsetBy: 2)
                    state = .code
                } else {
                    result.append(ch)
                    if ch == "\n" || ch == "\r" {
                        atLineStart = true
                    }
                    idx = source.index(after: idx)
                }

            case .singleQuote:
                result.append(ch)
                if ch == "\\" && peek(1, from: idx) != nil {
                    idx = source.index(after: idx)
                    result.append(source[idx])
                } else if ch == "'" {
                    state = .code
                    canStartRegex = false
                }
                idx = source.index(after: idx)

            case .doubleQuote:
                result.append(ch)
                if ch == "\\" && peek(1, from: idx) != nil {
                    idx = source.index(after: idx)
                    result.append(source[idx])
                } else if ch == "\"" {
                    state = .code
                    canStartRegex = false
                }
                idx = source.index(after: idx)

            case .regexLiteral:
                result.append(ch)
                if ch == "\\" && peek(1, from: idx) != nil {
                    idx = source.index(after: idx)
                    result.append(source[idx])
                } else if ch == "[" {
                    regexInCharClass = true
                } else if ch == "]" {
                    regexInCharClass = false
                } else if ch == "/" && !regexInCharClass {
                    state = .code
                    canStartRegex = false
                    idx = source.index(after: idx)
                    // Consume regex flags (e.g. gimsuy).
                    while idx < source.endIndex && source[idx].isLetter {
                        result.append(source[idx])
                        idx = source.index(after: idx)
                    }
                    continue
                } else if ch == "\n" || ch == "\r" {
                    // Unterminated regex literal fallback.
                    state = .code
                    atLineStart = true
                }
                idx = source.index(after: idx)

            case .templateLiteral:
                if ch == "\\" && peek(1, from: idx) != nil {
                    result.append(ch)
                    idx = source.index(after: idx)
                    result.append(source[idx])
                    idx = source.index(after: idx)
                } else if ch == "$" && peek(1, from: idx) == "{" {
                    result.append("${")
                    idx = source.index(idx, offsetBy: 2)
                    templateBraceStack.append(0)
                    state = .code
                    atLineStart = false
                    canStartRegex = true
                } else if ch == "`" {
                    result.append(ch)
                    idx = source.index(after: idx)
                    state = .code
                    canStartRegex = false
                } else {
                    result.append(ch)
                    idx = source.index(after: idx)
                }

            case .code:
                if atLineStart && (ch == " " || ch == "\t") {
                    result.append(ch)
                    idx = source.index(after: idx)
                    continue
                }

                if ch == "/" && peek(1, from: idx) == "/" {
                    flushWord()
                    result.append("//")
                    idx = source.index(idx, offsetBy: 2)
                    state = .lineComment
                    atLineStart = false
                    continue
                }

                if ch == "/" && peek(1, from: idx) == "*" {
                    flushWord()
                    result.append("/*")
                    idx = source.index(idx, offsetBy: 2)
                    state = .blockComment
                    atLineStart = false
                    continue
                }

                if atLineStart && templateBraceStack.isEmpty && source[idx...].hasPrefix("export") {
                    let afterExport = source.index(idx, offsetBy: 6)
                    let isWordBoundary: Bool
                    if afterExport == source.endIndex {
                        isWordBoundary = true
                    } else {
                        let nextChar = source[afterExport]
                        isWordBoundary = !isIdentPart(nextChar)
                    }

                    if isWordBoundary {
                        let (line, lineEnd) = readLine(from: idx)
                        let lineString = String(line)

                        if let transformed = transformExportLine(
                            lineString,
                            exportedPairs: &exportedPairs,
                            sawDefaultExport: &sawDefaultExport
                        ) {
                            sawAnyExport = true
                            result.append(transformed)
                            idx = lineEnd
                            atLineStart = false
                            canStartRegex = true
                            currentWord.removeAll(keepingCapacity: true)
                            continue
                        }
                    }
                }

                if ch == "'" {
                    flushWord()
                    state = .singleQuote
                    atLineStart = false
                } else if ch == "\"" {
                    flushWord()
                    state = .doubleQuote
                    atLineStart = false
                } else if ch == "`" {
                    flushWord()
                    state = .templateLiteral
                    atLineStart = false
                } else if ch == "/" && canStartRegex {
                    flushWord()
                    state = .regexLiteral
                    regexInCharClass = false
                    atLineStart = false
                } else if ch == "{" {
                    flushWord()
                    if !templateBraceStack.isEmpty {
                        templateBraceStack[templateBraceStack.count - 1] += 1
                    }
                    canStartRegex = true
                    atLineStart = false
                } else if ch == "}" {
                    flushWord()
                    if !templateBraceStack.isEmpty {
                        if templateBraceStack[templateBraceStack.count - 1] == 0 {
                            templateBraceStack.removeLast()
                            result.append(ch)
                            idx = source.index(after: idx)
                            state = .templateLiteral
                            continue
                        } else {
                            templateBraceStack[templateBraceStack.count - 1] -= 1
                        }
                    }
                    canStartRegex = true
                    atLineStart = false
                } else if ch == "\n" || ch == "\r" {
                    flushWord()
                    atLineStart = true
                } else if ch == " " || ch == "\t" {
                    flushWord()
                } else if currentWord.isEmpty && isIdentStart(ch) {
                    currentWord.append(ch)
                    atLineStart = false
                } else if !currentWord.isEmpty && isIdentPart(ch) {
                    currentWord.append(ch)
                    atLineStart = false
                } else {
                    flushWord()
                    atLineStart = false
                    if ch == ")" || ch == "]" || ch.isNumber {
                        canStartRegex = false
                    } else if "([,;:?!=<>+-*%&|^~".contains(ch) {
                        canStartRegex = true
                    }
                }

                result.append(ch)
                idx = source.index(after: idx)
            }
        }

        // Preserve line numbers on the first line where practical.
        var output = "(function () { \"use strict\";\n"
        output += result
        output += "\nconst __flitExports = {};\n"
        if sawDefaultExport {
            output += "if (typeof __flitDefaultExport !== \"undefined\") {\n"
            output += "  if (__flitDefaultExport && typeof __flitDefaultExport === \"object\") {\n"
            output += "    Object.assign(__flitExports, __flitDefaultExport);\n"
            output += "  }\n"
            output += "  __flitExports[\"default\"] = __flitDefaultExport;\n"
            output += "}\n"
        }

        var emittedNames = Set<String>()
        for pair in exportedPairs {
            let key = "\(pair.exportName)=\(pair.localName)"
            guard emittedNames.insert(key).inserted else { continue }
            output += "if (typeof \(pair.localName) !== \"undefined\") { __flitExports[\"\(pair.exportName)\"] = \(pair.localName); }\n"
        }

        if !sawAnyExport {
            output += "if (typeof items !== \"undefined\") { __flitExports[\"items\"] = items; }\n"
            output += "if (typeof run !== \"undefined\") { __flitExports[\"run\"] = run; }\n"
        }

        output += "return __flitExports;\n})();"
        return output
    }

    private static func transformExportLine(
        _ line: String,
        exportedPairs: inout [(exportName: String, localName: String)],
        sawDefaultExport: inout Bool
    ) -> String? {
        // export default ...
        if let match = firstRegexMatch(in: line, pattern: #"^export\s+default\s+(.*)$"#) {
            sawDefaultExport = true
            return "const __flitDefaultExport = \(match[1])"
        }

        // export async function[*] name ...
        if let match = firstRegexMatch(
            in: line,
            pattern: #"^export\s+(async\s+function\*?\s+([A-Za-z_$][A-Za-z0-9_$]*).*)$"#
        ) {
            exportedPairs.append((exportName: match[2], localName: match[2]))
            return match[1]
        }

        // export function[*] name ...
        if let match = firstRegexMatch(
            in: line,
            pattern: #"^export\s+(function\*?\s+([A-Za-z_$][A-Za-z0-9_$]*).*)$"#
        ) {
            exportedPairs.append((exportName: match[2], localName: match[2]))
            return match[1]
        }

        // export class Name ...
        if let match = firstRegexMatch(
            in: line,
            pattern: #"^export\s+(class\s+([A-Za-z_$][A-Za-z0-9_$]*).*)$"#
        ) {
            exportedPairs.append((exportName: match[2], localName: match[2]))
            return match[1]
        }

        // export const|let|var name ...
        if let match = firstRegexMatch(
            in: line,
            pattern: #"^export\s+((?:const|let|var)\s+([A-Za-z_$][A-Za-z0-9_$]*).*)$"#
        ) {
            exportedPairs.append((exportName: match[2], localName: match[2]))
            return match[1]
        }

        // export { a, b as c };
        if let match = firstRegexMatch(
            in: line,
            pattern: #"^export\s*\{([^}]*)\}\s*;?\s*$"#
        ) {
            let entries = match[1].split(separator: ",")
            for entry in entries {
                let parts = entry
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .split(separator: " ")
                    .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if parts.count == 1 {
                    exportedPairs.append((exportName: parts[0], localName: parts[0]))
                } else if parts.count == 3 && parts[1] == "as" {
                    exportedPairs.append((exportName: parts[2], localName: parts[0]))
                }
            }
            return "/* \(line) */"
        }

        return nil
    }

    private static func firstRegexMatch(in string: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let nsString = string as NSString
        let range = NSRange(location: 0, length: nsString.length)
        guard let match = regex.firstMatch(in: string, options: [], range: range) else {
            return nil
        }
        var groups: [String] = []
        for idx in 0..<match.numberOfRanges {
            let groupRange = match.range(at: idx)
            if groupRange.location == NSNotFound {
                groups.append("")
            } else {
                groups.append(nsString.substring(with: groupRange))
            }
        }
        return groups
    }

    // MARK: - Context Lifecycle & Host Injection

    private func ensureContext() throws -> ActiveContext {
        if let existing = activeContext {
            return existing
        }

        guard let vm = JSVirtualMachine(), let context = JSContext(virtualMachine: vm) else {
            throw JavaScriptPluginError.scriptLoadFailed("Unable to allocate JavaScriptCore VM or context.")
        }

        let lastExceptionBox = OSAllocatedUnfairLock<String?>(initialState: nil)
        context.exceptionHandler = { _, exception in
            let message = Self.formatJSException(exception)
            lastExceptionBox.withLock { $0 = message }
        }

        // Native dispatch callbacks only pass Sendable Strings across the boundary.
        let hostDispatch: @convention(block) (String, String, String) -> Void = { [weak self] id, method, argsJSON in
            Task { [weak self] in
                await self?.handleHostCall(id: id, method: method, argsJSON: argsJSON)
            }
        }
        context.setObject(hostDispatch, forKeyedSubscript: "__flitHostDispatch" as NSString)

        let logDispatch: @convention(block) (String, String) -> Void = { [weak self] level, message in
            Task { [weak self] in
                await self?.handleLog(level: level, message: message)
            }
        }
        context.setObject(logDispatch, forKeyedSubscript: "__flitLogDispatch" as NSString)

        let callCompleteDispatch: @convention(block) (String, Bool, String) -> Void = { [weak self] callIDString, ok, payloadJSON in
            guard let callID = UInt64(callIDString) else { return }
            Task { [weak self] in
                await self?.handleCallCompletion(id: callID, ok: ok, payloadJSON: payloadJSON)
            }
        }
        context.setObject(callCompleteDispatch, forKeyedSubscript: "__flitCallCompleteDispatch" as NSString)

        let randomBytesHex: @convention(block) (Int) -> String? = { count in
            guard count >= 0 && count <= 65_536 else { return nil }
            if count == 0 { return "" }
            var bytes = [UInt8](repeating: 0, count: count)
            let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
            guard status == errSecSuccess else { return nil }
            let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
            var utf8: [UInt8] = []
            utf8.reserveCapacity(count * 2)
            for byte in bytes {
                utf8.append(hexDigits[Int(byte >> 4)])
                utf8.append(hexDigits[Int(byte & 0x0f)])
            }
            return String(decoding: utf8, as: UTF8.self)
        }
        context.setObject(randomBytesHex, forKeyedSubscript: "__flitRandomBytesHex" as NSString)

        // Bootstrap Promise registry, console, and globalThis.flit API.
        context.evaluateScript(Self.bootstrapShimScript, withSourceURL: URL(string: "flit://runtime/bootstrap.js"))
        if let err = lastExceptionBox.withLock({ $0 }) {
            throw JavaScriptPluginError.scriptLoadFailed(err)
        }

        // Normalize and evaluate the zero-build plugin ES module.
        let normalizedSource = Self.normalizeESModule(scriptSource)
        let sourceURL = URL(string: "flit://plugins/\(record.id)/\(record.manifest.entry ?? "main.js")")
        let exports = context.evaluateScript(normalizedSource, withSourceURL: sourceURL)
        if let err = lastExceptionBox.withLock({ $0 }) {
            throw JavaScriptPluginError.scriptLoadFailed(err)
        }
        guard let exports, !exports.isUndefined && !exports.isNull && exports.isObject else {
            throw JavaScriptPluginError.scriptLoadFailed("Module did not evaluate to an exports object.")
        }

        guard let resolveFn = context.objectForKeyedSubscript("__flitResolve"),
              let rejectFn = context.objectForKeyedSubscript("__flitReject"),
              let invokeFn = context.objectForKeyedSubscript("__flitInvoke"),
              !resolveFn.isUndefined,
              !rejectFn.isUndefined,
              !invokeFn.isUndefined else {
            throw JavaScriptPluginError.scriptLoadFailed("Failed to initialize JavaScriptCore runtime bridge.")
        }

        let created = ActiveContext(
            vm: vm,
            context: context,
            exports: exports,
            resolveFn: resolveFn,
            rejectFn: rejectFn,
            invokeFn: invokeFn,
            lastExceptionBox: lastExceptionBox
        )
        self.activeContext = created
        return created
    }

    private func invokeExportedFunction(name: String, argumentsJSON: String) async throws -> String {
        let active = try ensureContext()
        let callID = nextCallID
        nextCallID += 1

        let timeoutSeconds = defaultTimeoutSeconds
        let timeoutTask = Task { [weak self] in
            let ns = UInt64(timeoutSeconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return }
            await self?.failCall(id: callID, error: JavaScriptPluginError.timeout(seconds: timeoutSeconds))
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pendingCalls[callID] = continuation
                active.lastExceptionBox.withLock { $0 = nil }
                active.invokeFn.call(withArguments: [active.exports, name, String(callID), argumentsJSON])
                if let err = active.lastExceptionBox.withLock({ value -> String? in
                    let current = value
                    value = nil
                    return current
                }) {
                    failCall(id: callID, error: JavaScriptPluginError.jsException(err))
                }
            }
        } onCancel: { [weak self] in
            Task { [weak self] in
                await self?.failCall(id: callID, error: CancellationError())
            }
        }
    }

    private func handleCallCompletion(id: UInt64, ok: Bool, payloadJSON: String) {
        guard let continuation = pendingCalls.removeValue(forKey: id) else { return }
        if ok {
            continuation.resume(returning: payloadJSON)
            return
        }

        if let data = payloadJSON.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let kind = dict["kind"] as? String {
            let message = dict["message"] as? String ?? "Unknown plugin error"
            switch kind {
            case "functionNotFound":
                continuation.resume(throwing: JavaScriptPluginError.functionNotFound(message))
            case "invalidResponse":
                continuation.resume(throwing: JavaScriptPluginError.invalidResponse(message))
            default:
                continuation.resume(throwing: JavaScriptPluginError.jsException(message))
            }
        } else {
            continuation.resume(throwing: JavaScriptPluginError.jsException(payloadJSON))
        }
    }

    private func failCall(id: UInt64, error: Error) {
        guard let continuation = pendingCalls.removeValue(forKey: id) else { return }
        continuation.resume(throwing: error)
    }

    private func failAllPendingCalls(with error: Error) {
        let calls = pendingCalls
        pendingCalls.removeAll()
        for continuation in calls.values {
            continuation.resume(throwing: error)
        }
    }

    private func resolvePromise(id: String, resultJSON: String?, error: String?) {
        guard let active = activeContext else { return }
        active.lastExceptionBox.withLock { $0 = nil }
        if let error {
            active.rejectFn.call(withArguments: [id, error])
        } else {
            active.resolveFn.call(withArguments: [id, resultJSON ?? ""])
        }
        if let err = active.lastExceptionBox.withLock({ value -> String? in
            let current = value
            value = nil
            return current
        }) {
            Task {
                await hostBridge.log(level: "error", message: "[\(record.id)] \(err)")
            }
        }
    }

    // MARK: - Host Capability Dispatch

    private func currentGuard() -> PluginCapabilityGuard {
        let settings = settingsStore.allValues(for: record.manifest)
        return PluginCapabilityGuard(
            pluginID: record.id,
            rawPermissions: record.approvedPermissions,
            source: record.source,
            localExecApproved: record.localExecApproved,
            settings: settings,
            protectedWritePaths: protectedWritePaths
        )
    }

    private func handleLog(level: String, message: String) async {
        await hostBridge.log(level: level, message: "[\(record.id)] \(message)")
    }

    private func handleHostCall(id: String, method: String, argsJSON: String) async {
        do {
            let resultJSON = try await dispatchHostMethod(method: method, argsJSON: argsJSON)
            resolvePromise(id: id, resultJSON: resultJSON, error: nil)
        } catch {
            resolvePromise(id: id, resultJSON: nil, error: error.localizedDescription)
        }
    }

    private func dispatchHostMethod(method: String, argsJSON: String) async throws -> String {
        let args = try Self.decodeArgsDictionary(from: argsJSON)
        let guardChecker = currentGuard()

        switch method {
        case "fetch":
            return try await handleFetch(args: args, guardChecker: guardChecker)

        case "fs.list":
            return try handleFSList(args: args, guardChecker: guardChecker)

        case "fs.read":
            return try handleFSRead(args: args, guardChecker: guardChecker)

        case "fs.write":
            return try handleFSWrite(args: args, guardChecker: guardChecker)

        case "fs.exists":
            return try handleFSExists(args: args, guardChecker: guardChecker)

        case "openURL":
            guard let raw = args["url"] as? String, let url = URL(string: raw) else {
                throw PluginCapabilityError.invalidURL(String(describing: args["url"] ?? ""))
            }
            try guardChecker.checkURLOpen(url)
            try await hostBridge.openURL(url)
            return "true"

        case "openFile":
            guard let path = args["path"] as? String else {
                throw PluginCapabilityError.invalidPath("")
            }
            try guardChecker.checkFileOpen(path)
            try await hostBridge.openFile(path)
            return "true"

        case "revealInFinder":
            guard let path = args["path"] as? String else {
                throw PluginCapabilityError.invalidPath("")
            }
            try guardChecker.checkFileOpen(path)
            try await hostBridge.revealInFinder(path)
            return "true"

        case "clipboard.read":
            try guardChecker.checkClipboardRead()
            let text = try await hostBridge.readClipboard()
            return try Self.encodeJSONString(text)

        case "clipboard.write":
            try guardChecker.checkClipboardWrite()
            let text = args["text"] as? String ?? ""
            try await hostBridge.writeClipboard(text)
            return "true"

        case "paste":
            try guardChecker.checkPaste()
            let text = args["text"] as? String ?? ""
            try await hostBridge.pasteText(text)
            return "true"

        case "cache.get":
            guard let key = args["key"] as? String else {
                throw JavaScriptPluginError.invalidResponse("cache.get requires a key.")
            }
            if let valueJSON = cacheStore.get(pluginID: record.id, key: key) {
                return valueJSON
            }
            return "null"

        case "cache.set":
            guard let key = args["key"] as? String else {
                throw JavaScriptPluginError.invalidResponse("cache.set requires a key.")
            }
            let valueJSON = args["valueJSON"] as? String ?? "null"
            let ttlSeconds: TimeInterval?
            if let number = args["ttlSeconds"] as? NSNumber {
                ttlSeconds = number.doubleValue
            } else {
                ttlSeconds = nil
            }
            cacheStore.set(pluginID: record.id, key: key, valueJSON: valueJSON, ttlSeconds: ttlSeconds)
            return "true"

        case "cache.delete":
            guard let key = args["key"] as? String else {
                throw JavaScriptPluginError.invalidResponse("cache.delete requires a key.")
            }
            cacheStore.delete(pluginID: record.id, key: key)
            return "true"

        case "exec":
            return try await handleExec(args: args, guardChecker: guardChecker)

        default:
            throw JavaScriptPluginError.jsException("Unknown flit host method: \(method)")
        }
    }

    private func handleFetch(args: [String: Any], guardChecker: PluginCapabilityGuard) async throws -> String {
        guard let rawURL = args["url"] as? String, let url = URL(string: rawURL) else {
            throw PluginCapabilityError.invalidURL(String(describing: args["url"] ?? ""))
        }
        try guardChecker.checkFetch(url: url)

        let options = args["options"] as? [String: Any] ?? [:]
        let method = (options["method"] as? String)?.uppercased() ?? "GET"
        var headers: [String: String] = [:]
        if let rawHeaders = options["headers"] as? [String: Any] {
            for (k, v) in rawHeaders {
                headers[k] = String(describing: v)
            }
        }
        let body: String?
        if let rawBody = options["body"] as? String {
            body = rawBody
        } else if let rawBody = options["body"], !(rawBody is NSNull),
                  JSONSerialization.isValidJSONObject(rawBody),
                  let bodyData = try? JSONSerialization.data(withJSONObject: rawBody) {
            body = String(data: bodyData, encoding: .utf8)
        } else {
            body = nil
        }

        let response = try await hostBridge.fetch(
            url: url,
            method: method,
            headers: headers,
            body: body,
            validateRedirect: { redirectedURL in
                try guardChecker.checkFetch(url: redirectedURL)
            }
        )
        let payload: [String: Any] = [
            "status": response.status,
            "headers": response.headers,
            "body": response.body
        ]
        return try Self.encodeJSONObject(payload)
    }

    private func handleFSList(args: [String: Any], guardChecker: PluginCapabilityGuard) throws -> String {
        guard let dirPath = args["dirPath"] as? String else {
            throw PluginCapabilityError.invalidPath("")
        }
        let rootURL = try guardChecker.checkFSRead(path: dirPath)
        let options = args["options"] as? [String: Any] ?? [:]

        let normalizedExt: String?
        if let rawExt = options["ext"] as? String {
            let trimmed = rawExt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.isEmpty {
                normalizedExt = nil
            } else {
                normalizedExt = trimmed.hasPrefix(".") ? String(trimmed.dropFirst()) : trimmed
            }
        } else {
            normalizedExt = nil
        }

        let recursive = options["recursive"] as? Bool ?? false
        let limit: Int
        if let limitNum = options["limit"] as? NSNumber {
            limit = max(1, min(limitNum.intValue, 5_000))
        } else {
            limit = 500
        }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
            return "[]"
        }

        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]

        let rootPath = rootURL.path.hasSuffix("/") ? String(rootURL.path.dropLast()) : rootURL.path
        let rootPrefix = rootPath + "/"
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var results: [[String: Any]] = []

        func appendEntry(_ entryURL: URL, values: URLResourceValues) {
            if results.count >= limit { return }
            let isDirectory = values.isDirectory ?? false
            if let ext = normalizedExt {
                if isDirectory { return }
                if entryURL.pathExtension.lowercased() != ext { return }
            }

            // Ensure symlinks cannot expose targets outside the allowed fs:read scope.
            if values.isSymbolicLink == true {
                guard (try? guardChecker.checkFSRead(path: entryURL.path)) != nil else {
                    return
                }
            }

            let entryPath = entryURL.standardizedFileURL.path
            let relativePath: String
            if entryPath.hasPrefix(rootPrefix) {
                relativePath = String(entryPath.dropFirst(rootPrefix.count))
            } else {
                relativePath = entryURL.lastPathComponent
            }
            let relativeDir = (relativePath as NSString).deletingLastPathComponent
            let name = entryURL.lastPathComponent
            let basename = entryURL.deletingPathExtension().lastPathComponent
            let size = values.fileSize ?? 0
            let modifiedAt = values.contentModificationDate.map { isoFormatter.string(from: $0) } ?? ""

            results.append([
                "path": entryPath,
                "name": name,
                "basename": basename,
                "relativePath": relativePath,
                "relativeDir": relativeDir == "." ? "" : relativeDir,
                "isDirectory": isDirectory,
                "size": size,
                "modifiedAt": modifiedAt
            ])
        }

        if recursive {
            let enumOptions: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles]
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: Array(keys),
                options: enumOptions
            ) else {
                return "[]"
            }

            while let next = enumerator.nextObject() as? URL {
                if results.count >= limit { break }
                guard let values = try? next.resourceValues(forKeys: keys) else { continue }
                appendEntry(next, values: values)
            }
        } else {
            let contents = (try? fm.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            )) ?? []

            for entryURL in contents {
                if results.count >= limit { break }
                guard let values = try? entryURL.resourceValues(forKeys: keys) else { continue }
                appendEntry(entryURL, values: values)
            }
        }

        return try Self.encodeJSONObject(results)
    }

    private func handleFSRead(args: [String: Any], guardChecker: PluginCapabilityGuard) throws -> String {
        guard let filePath = args["filePath"] as? String else {
            throw PluginCapabilityError.invalidPath("")
        }
        let resolvedURL = try guardChecker.checkFSRead(path: filePath)
        let data = try Data(contentsOf: resolvedURL)
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        return try Self.encodeJSONString(text)
    }

    private func handleFSWrite(args: [String: Any], guardChecker: PluginCapabilityGuard) throws -> String {
        guard let filePath = args["filePath"] as? String else {
            throw PluginCapabilityError.invalidPath("")
        }
        let resolvedURL = try guardChecker.checkFSWrite(path: filePath)
        let content = args["content"] as? String ?? ""
        guard let data = content.data(using: .utf8) else {
            throw JavaScriptPluginError.jsException("Failed to encode file contents as UTF-8.")
        }

        let parent = resolvedURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try data.write(to: resolvedURL, options: .atomic)
        return "true"
    }

    private func handleFSExists(args: [String: Any], guardChecker: PluginCapabilityGuard) throws -> String {
        guard let path = args["path"] as? String else {
            throw PluginCapabilityError.invalidPath("")
        }
        let resolvedURL = try guardChecker.checkFSRead(path: path)
        let exists = FileManager.default.fileExists(atPath: resolvedURL.path)
        return exists ? "true" : "false"
    }

    private func handleExec(args: [String: Any], guardChecker: PluginCapabilityGuard) async throws -> String {
        try guardChecker.checkExecLocal()
        guard let executable = args["executable"] as? String else {
            throw JavaScriptPluginError.jsException("flit.exec requires an executable string.")
        }
        let arguments = (args["args"] as? [Any])?.map { String(describing: $0) } ?? []
        let options = args["options"] as? [String: Any] ?? [:]
        let cwd = options["cwd"] as? String

        let output = try await hostBridge.execLocal(executable: executable, arguments: arguments, cwd: cwd)
        let payload: [String: Any] = [
            "exitCode": Int(output.exitCode),
            "stdout": output.stdout,
            "stderr": output.stderr
        ]
        return try Self.encodeJSONObject(payload)
    }

    // MARK: - JSON Serialization & Decoding Helpers

    private static func decodeArgsDictionary(from json: String) throws -> [String: Any] {
        guard let data = json.data(using: .utf8) else { return [:] }
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return object as? [String: Any] ?? [:]
    }

    private func encodeJSONArray(_ values: [Any]) throws -> String {
        try Self.encodeJSONObject(values)
    }

    private static func encodeJSONObject(_ value: Any) throws -> String {
        guard JSONSerialization.isValidJSONObject(value) else {
            throw JavaScriptPluginError.invalidResponse("Unable to serialize plugin payload to JSON.")
        }
        let data = try JSONSerialization.data(withJSONObject: value, options: [])
        guard let string = String(data: data, encoding: .utf8) else {
            throw JavaScriptPluginError.invalidResponse("Failed to encode JSON bytes as UTF-8.")
        }
        return string
    }

    private static func encodeJSONString(_ string: String) throws -> String {
        let data = try JSONEncoder().encode(string)
        guard let json = String(data: data, encoding: .utf8) else {
            throw JavaScriptPluginError.invalidResponse("Failed to encode string as JSON.")
        }
        return json
    }

    private static func encodeItemPayloadForJS(_ item: PluginItemPayload) -> [String: Any] {
        var dict: [String: Any] = [
            "id": item.itemID,
            "itemID": item.itemID,
            "pluginID": item.pluginID,
            "stepID": item.stepID,
            "data": item.data
        ]
        if let title = item.data["title"] {
            dict["title"] = title
        }
        if let pushesStepID = item.pushesStepID {
            dict["pushesStepID"] = pushesStepID
        }
        if let pushTitle = item.pushTitle {
            dict["pushTitle"] = pushTitle
        }
        if let pushPlaceholder = item.pushPlaceholder {
            dict["pushPlaceholder"] = pushPlaceholder
        }
        if let urlTemplate = item.urlTemplate {
            dict["urlTemplate"] = urlTemplate
        }
        return dict
    }

    private static func decodeStepResponse(from rawJSON: String) throws -> PluginStepResponse {
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "null" {
            return PluginStepResponse(view: .list, showPreview: false, items: [])
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw JavaScriptPluginError.invalidResponse("Non-UTF-8 response from items().")
        }

        let decoder = JSONDecoder()
        if trimmed.hasPrefix("[") {
            let items = try decoder.decode([PluginListItemDTO].self, from: data)
            let hasPreview = items.contains(where: { $0.preview != nil })
            return PluginStepResponse(
                view: hasPreview ? .listWithPreview : .list,
                showPreview: hasPreview,
                items: items
            )
        }

        if trimmed.hasPrefix("{") {
            return try decoder.decode(PluginStepResponse.self, from: data)
        }

        throw JavaScriptPluginError.invalidResponse("items() must return an array or step response object, got: \(trimmed.prefix(120))")
    }

    private static func decodeExecutionResult(from rawJSON: String) throws -> PluginExecutionResult {
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "null" {
            return PluginExecutionResult(message: nil, shouldDismiss: true)
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw JavaScriptPluginError.invalidResponse("Non-UTF-8 response from run().")
        }

        if trimmed.hasPrefix("\"") {
            let message = try JSONDecoder().decode(String.self, from: data)
            return PluginExecutionResult(message: message, shouldDismiss: true)
        }

        if trimmed.hasPrefix("{") {
            return try JSONDecoder().decode(PluginExecutionResult.self, from: data)
        }

        throw JavaScriptPluginError.invalidResponse("run() must return void, a string, or an execution result object, got: \(trimmed.prefix(120))")
    }

    private static func formatJSException(_ exception: JSValue?) -> String {
        guard let exception else { return "Unknown JavaScript exception." }
        let message = exception.toString() ?? "Unknown JavaScript exception."
        if let line = exception.objectForKeyedSubscript("line"), !line.isUndefined {
            return "\(message) (line \(line.toInt32()))"
        }
        return message
    }

    // MARK: - JS Bootstrap Shim

    private static let bootstrapShimScript = #"""
    (function (global) {
      "use strict";

      const __pending = new Map();
      let __nextId = 1;

      function __formatArgs(args) {
        return Array.prototype.map.call(args, function (item) {
          if (typeof item === "string") return item;
          if (item instanceof Error) return item.stack || item.message || String(item);
          try {
            return JSON.stringify(item);
          } catch (_err) {
            return String(item);
          }
        }).join(" ");
      }

      global.__flitResolve = function (id, jsonResult) {
        const entry = __pending.get(id);
        if (!entry) return;
        __pending.delete(id);
        if (jsonResult === undefined || jsonResult === null || jsonResult === "") {
          entry.resolve(undefined);
          return;
        }
        try {
          entry.resolve(JSON.parse(jsonResult));
        } catch (_err) {
          entry.resolve(jsonResult);
        }
      };

      global.__flitReject = function (id, errorMessage) {
        const entry = __pending.get(id);
        if (!entry) return;
        __pending.delete(id);
        entry.reject(new Error(String(errorMessage || "Plugin host error")));
      };

      function __callHost(method, args) {
        const id = String(__nextId++);
        return new Promise(function (resolve, reject) {
          __pending.set(id, { resolve: resolve, reject: reject });
          try {
            const payload = JSON.stringify(args === undefined ? {} : args);
            global.__flitHostDispatch(id, method, payload);
          } catch (err) {
            __pending.delete(id);
            reject(err);
          }
        });
      }

      global.__flitCompleteCall = function (callId, ok, payloadJSON) {
        try {
          global.__flitCallCompleteDispatch(
            String(callId),
            Boolean(ok),
            payloadJSON == null ? "" : String(payloadJSON)
          );
        } catch (_err) {}
      };

      global.__flitInvoke = function (exportObj, fnName, callId, argsJSON) {
        const fn = exportObj && exportObj[fnName];
        if (typeof fn !== "function") {
          global.__flitCompleteCall(
            callId,
            false,
            JSON.stringify({ kind: "functionNotFound", message: fnName })
          );
          return;
        }

        let args;
        try {
          args = JSON.parse(argsJSON);
        } catch (err) {
          global.__flitCompleteCall(
            callId,
            false,
            JSON.stringify({ kind: "invalidResponse", message: String((err && err.message) || err) })
          );
          return;
        }

        Promise.resolve()
          .then(function () {
            return fn.apply(exportObj, Array.isArray(args) ? args : []);
          })
          .then(function (result) {
            const serialized = result === undefined ? "null" : JSON.stringify(result);
            global.__flitCompleteCall(callId, true, serialized === undefined ? "null" : serialized);
          })
          .catch(function (err) {
            const msg = err && err.message ? String(err.message) : String(err);
            global.__flitCompleteCall(
              callId,
              false,
              JSON.stringify({ kind: "jsException", message: msg })
            );
          });
      };

      global.console = {
        log: function () { global.__flitLogDispatch("info", __formatArgs(arguments)); },
        info: function () { global.__flitLogDispatch("info", __formatArgs(arguments)); },
        warn: function () { global.__flitLogDispatch("warn", __formatArgs(arguments)); },
        error: function () { global.__flitLogDispatch("error", __formatArgs(arguments)); }
      };

      if (typeof global.crypto !== "object" || !global.crypto || typeof global.crypto.getRandomValues !== "function") {
        function __isIntegerTypedArray(value) {
          if (!value || typeof value !== "object" || !ArrayBuffer.isView(value)) {
            return false;
          }
          if (value instanceof DataView) {
            return false;
          }
          return (
            value instanceof Int8Array ||
            value instanceof Uint8Array ||
            value instanceof Uint8ClampedArray ||
            value instanceof Int16Array ||
            value instanceof Uint16Array ||
            value instanceof Int32Array ||
            value instanceof Uint32Array ||
            (typeof BigInt64Array !== "undefined" && value instanceof BigInt64Array) ||
            (typeof BigUint64Array !== "undefined" && value instanceof BigUint64Array)
          );
        }

        function __getRandomValues(typedArray) {
          if (!__isIntegerTypedArray(typedArray)) {
            throw new TypeError("Expected an integer TypedArray");
          }
          const byteLength = typedArray.byteLength;
          if (byteLength > 65536) {
            throw new RangeError("QuotaExceededError: requested byteLength exceeds 65536");
          }
          if (byteLength > 0) {
            const hex = global.__flitRandomBytesHex(byteLength);
            if (typeof hex !== "string" || hex.length !== byteLength * 2) {
              throw new Error("CSPRNG failed");
            }
            const target = new Uint8Array(typedArray.buffer, typedArray.byteOffset, byteLength);
            for (let i = 0; i < byteLength; i++) {
              target[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
            }
          }
          return typedArray;
        }

        function __randomUUID() {
          const buf = new Uint8Array(16);
          __getRandomValues(buf);
          buf[6] = (buf[6] & 0x0f) | 0x40;
          buf[8] = (buf[8] & 0x3f) | 0x80;
          let hex = "";
          for (let i = 0; i < 16; i++) {
            hex += buf[i].toString(16).padStart(2, "0");
          }
          return (
            hex.slice(0, 8) + "-" +
            hex.slice(8, 12) + "-" +
            hex.slice(12, 16) + "-" +
            hex.slice(16, 20) + "-" +
            hex.slice(20, 32)
          );
        }

        global.crypto = {
          getRandomValues: __getRandomValues,
          randomUUID: __randomUUID
        };
      }

      global.flit = {
        fetch: function (url, options) {
          return __callHost("fetch", { url: String(url), options: options || {} }).then(function (res) {
            const bodyStr = res && typeof res.body === "string" ? res.body : "";
            const status = res && typeof res.status === "number" ? res.status : 0;
            const headers = (res && res.headers) || {};
            return {
              ok: status >= 200 && status < 300,
              status: status,
              headers: headers,
              text: function () { return Promise.resolve(bodyStr); },
              json: function () {
                try {
                  return Promise.resolve(JSON.parse(bodyStr));
                } catch (err) {
                  return Promise.reject(err);
                }
              }
            };
          });
        },

        fs: {
          list: function (dirPath, options) {
            return __callHost("fs.list", { dirPath: String(dirPath), options: options || {} });
          },
          read: function (filePath) {
            return __callHost("fs.read", { filePath: String(filePath) });
          },
          write: function (filePath, content) {
            return __callHost("fs.write", { filePath: String(filePath), content: String(content) });
          },
          exists: function (path) {
            return __callHost("fs.exists", { path: String(path) });
          }
        },

        openURL: function (url) {
          return __callHost("openURL", { url: String(url) });
        },

        openFile: function (path) {
          return __callHost("openFile", { path: String(path) });
        },

        revealInFinder: function (path) {
          return __callHost("revealInFinder", { path: String(path) });
        },

        clipboard: {
          read: function () {
            return __callHost("clipboard.read", {});
          },
          write: function (text) {
            return __callHost("clipboard.write", { text: String(text) });
          }
        },

        paste: function (text) {
          return __callHost("paste", { text: String(text) });
        },

        cache: {
          get: function (key) {
            return __callHost("cache.get", { key: String(key) });
          },
          set: function (key, value, ttlSeconds) {
            return __callHost("cache.set", {
              key: String(key),
              valueJSON: value === undefined ? "null" : JSON.stringify(value),
              ttlSeconds: ttlSeconds === undefined || ttlSeconds === null ? null : Number(ttlSeconds)
            });
          },
          delete: function (key) {
            return __callHost("cache.delete", { key: String(key) });
          }
        },

        exec: function (executable, args, options) {
          return __callHost("exec", {
            executable: String(executable),
            args: Array.isArray(args) ? args : [],
            options: options || {}
          });
        },

        log: function () {
          global.__flitLogDispatch("info", __formatArgs(arguments));
          return Promise.resolve();
        }
      };
    })(globalThis);
    """#
}
