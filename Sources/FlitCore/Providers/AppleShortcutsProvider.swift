import Foundation
import os

/// Abstraction over macOS `/usr/bin/shortcuts` execution so `AppleShortcutsProvider`
/// can be unit tested without invoking the Shortcuts CLI.
public protocol AppleShortcutsRunning: Sendable {
    /// Lists the names of available macOS Shortcuts.
    func listShortcuts() async throws -> [String]

    /// Runs the named shortcut with optional stdin text and returns its stdout output.
    func runShortcut(name: String, input: String?) async throws -> String
}

/// Real `AppleShortcutsRunning` implementation backed by `/usr/bin/shortcuts`.
/// Uses `Process` argument arrays directly without shell interpolation.
public struct SystemAppleShortcutsRunner: AppleShortcutsRunning, Sendable {
    public static let defaultExecutableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")

    public let executableURL: URL

    public init(executableURL: URL = SystemAppleShortcutsRunner.defaultExecutableURL) {
        self.executableURL = executableURL
    }

    public func listShortcuts() async throws -> [String] {
        let output = try await runProcess(arguments: ["list"], input: nil)
        var seen = Set<String>()
        var names: [String] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            names.append(trimmed)
        }
        return names
    }

    public func runShortcut(name: String, input: String?) async throws -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw FlitActionError.executionFailed("Shortcut name cannot be empty.")
        }
        return try await runProcess(arguments: ["run", trimmedName], input: input)
    }

    // MARK: - Process Execution

    private func runProcess(arguments: [String], input: String?) async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw FlitActionError.executionFailed(
                "Apple Shortcuts CLI is unavailable at \(executableURL.path)."
            )
        }

        let executable = executableURL
        let stdinData = input.map { Data($0.utf8) }

        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdinPipe: Pipe?
            if stdinData != nil {
                let pipe = Pipe()
                process.standardInput = pipe
                stdinPipe = pipe
            } else {
                process.standardInput = FileHandle.nullDevice
                stdinPipe = nil
            }

            let stdoutFD = stdoutPipe.fileHandleForReading.fileDescriptor
            let stderrFD = stderrPipe.fileHandleForReading.fileDescriptor
            let stdoutBox = OSAllocatedUnfairLock(initialState: Data())
            let stderrBox = OSAllocatedUnfairLock(initialState: Data())
            let ioGroup = DispatchGroup()

            ioGroup.enter()
            ioGroup.enter()
            if stdinPipe != nil {
                ioGroup.enter()
            }

            process.terminationHandler = { terminatedProcess in
                ioGroup.notify(queue: .global(qos: .userInitiated)) {
                    // Explicitly close read ends now that draining has completed.
                    try? stdoutPipe.fileHandleForReading.close()
                    try? stderrPipe.fileHandleForReading.close()

                    let stdoutData = stdoutBox.withLock { $0 }
                    let stderrData = stderrBox.withLock { $0 }
                    let stdoutText = String(data: stdoutData, encoding: .utf8) ?? ""
                    let stderrText = String(data: stderrData, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    guard terminatedProcess.terminationStatus == 0 else {
                        let fallback = "shortcuts exited with status \(terminatedProcess.terminationStatus)."
                        continuation.resume(
                            throwing: FlitActionError.executionFailed(stderrText.isEmpty ? fallback : stderrText)
                        )
                        return
                    }

                    continuation.resume(returning: stdoutText)
                }
            }

            do {
                try process.run()
            } catch {
                ioGroup.leave()
                ioGroup.leave()
                if stdinPipe != nil {
                    ioGroup.leave()
                }
                try? stdoutPipe.fileHandleForWriting.close()
                try? stderrPipe.fileHandleForWriting.close()
                try? stdoutPipe.fileHandleForReading.close()
                try? stderrPipe.fileHandleForReading.close()
                try? stdinPipe?.fileHandleForWriting.close()
                try? stdinPipe?.fileHandleForReading.close()
                continuation.resume(
                    throwing: FlitActionError.executionFailed(
                        "Failed to run \(executable.lastPathComponent): \(error.localizedDescription)"
                    )
                )
                return
            }

            // Close parent-side ends so EOF propagates cleanly to child/readers.
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            try? stdinPipe?.fileHandleForReading.close()

            DispatchQueue.global(qos: .userInitiated).async {
                let data = Self.readAll(from: stdoutFD)
                stdoutBox.withLock { $0 = data }
                ioGroup.leave()
            }

            DispatchQueue.global(qos: .userInitiated).async {
                let data = Self.readAll(from: stderrFD)
                stderrBox.withLock { $0 = data }
                ioGroup.leave()
            }

            if let stdinPipe, let stdinData {
                let writeHandle = stdinPipe.fileHandleForWriting
                let stdinFD = writeHandle.fileDescriptor
                DispatchQueue.global(qos: .userInitiated).async {
                    Self.writeAll(stdinData, to: stdinFD)
                    try? writeHandle.close()
                    ioGroup.leave()
                }
            }
        }
    }

    private static func readAll(from fd: Int32) -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else { return 0 }
                return read(fd, baseAddress, rawBuffer.count)
            }
            if bytesRead > 0 {
                result.append(buffer, count: bytesRead)
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        return result
    }

    private static func writeAll(_ data: Data, to fd: Int32) {
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = write(
                    fd,
                    baseAddress.advanced(by: totalWritten),
                    rawBuffer.count - totalWritten
                )
                if written > 0 {
                    totalWritten += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}

/// Exposes macOS Shortcuts via a single Stage-1 `Shortcuts` action with an in-memory TTL cache
/// for sub-millisecond Stage-2 target filtering.
public final class AppleShortcutsProvider: ActionProvider, Sendable {
    public static let actionID = "apple-shortcuts"
    public static let defaultCacheTTL: TimeInterval = 60
    public static let iconSpec: IconSpec = .sfSymbol(name: "square.stack.3d.up.fill", tintHex: "#5E5CE6")

    private struct CachedShortcut: Sendable {
        let name: String
        let searchEntry: PreparedSearchEntry
    }

    private struct CacheState: Sendable {
        var entries: [CachedShortcut] = []
        var lastRefreshed: Date?
    }

    public let id: String = "AppleShortcutsProvider"
    public let cacheTTL: TimeInterval

    private let runner: any AppleShortcutsRunning
    private let nowProvider: @Sendable () -> Date
    private let cache: OSAllocatedUnfairLock<CacheState>

    public init(
        runner: any AppleShortcutsRunning = SystemAppleShortcutsRunner(),
        cacheTTL: TimeInterval = AppleShortcutsProvider.defaultCacheTTL,
        nowProvider: @escaping @Sendable () -> Date = { .now }
    ) {
        self.runner = runner
        self.cacheTTL = cacheTTL
        self.nowProvider = nowProvider
        self.cache = OSAllocatedUnfairLock(initialState: CacheState())
    }

    // MARK: - Cache Management

    /// Pre-warms or refreshes the cached shortcut list from the configured runner.
    /// Existing cached entries are preserved if the refresh fails.
    public func refreshCache() async {
        do {
            let names = try await runner.listShortcuts()
            let now = nowProvider()
            var seen = Set<String>()
            var entries: [CachedShortcut] = []
            entries.reserveCapacity(names.count)
            for name in names {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
                entries.append(CachedShortcut(name: trimmed, searchEntry: PreparedSearchEntry(trimmed)))
            }
            let finalEntries = entries
            cache.withLock { state in
                state.entries = finalEntries
                state.lastRefreshed = now
            }
        } catch {
            // Preserve existing cache on transient CLI failures.
        }
    }

    private func isCacheFresh(at now: Date) -> Bool {
        cache.withLock { state in
            guard let lastRefreshed = state.lastRefreshed else { return false }
            return now.timeIntervalSince(lastRefreshed) < cacheTTL
        }
    }

    // MARK: - ActionProvider

    public func actions() -> [FlitAction] {
        [
            FlitAction(
                id: Self.actionID,
                title: "Shortcuts",
                aliases: ["shortcut", "apple shortcuts", "siri", "run shortcut"],
                subtitle: "Run macOS Shortcuts",
                kind: .custom,
                icon: Self.iconSpec,
                requiresTarget: true,
                placeholder: "Search shortcuts...",
                providerID: id,
                basePriority: 55
            )
        ]
    }

    public func targetsSync(for action: FlitAction, query: String) -> [TargetItem]? {
        guard action.id == Self.actionID else { return [] }
        let snapshot: [CachedShortcut]? = cache.withLock { state in
            guard state.lastRefreshed != nil else { return nil }
            return state.entries
        }
        guard let snapshot else { return nil }
        return Self.filterAndRank(entries: snapshot, query: query)
    }

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        guard action.id == Self.actionID else { return [] }
        if !isCacheFresh(at: nowProvider()) {
            await refreshCache()
        }
        let snapshot = cache.withLock { $0.entries }
        return Self.filterAndRank(entries: snapshot, query: query)
    }

    public func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        guard action.id == Self.actionID else {
            throw FlitActionError.actionNotFound(actionID: action.id)
        }
        guard let target else {
            throw FlitActionError.missingTarget(actionTitle: action.title)
        }

        let output = try await runner.runShortcut(name: target.title, input: nil)
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return .success(Self.formatOutput(trimmed), shouldDismiss: true)
        }
        return .success("Ran shortcut \"\(target.title)\"", shouldDismiss: true)
    }

    // MARK: - Helpers

    private static func filterAndRank(entries: [CachedShortcut], query: String) -> [TargetItem] {
        let preparedQuery = FuzzyMatcher.prepareQuery(query)
        if preparedQuery.isEmpty {
            return entries.map { entry in
                makeTargetItem(name: entry.name, matchScore: 0, matchedRanges: [])
            }
        }

        var matches: [TargetItem] = []
        matches.reserveCapacity(min(entries.count, 32))
        for entry in entries {
            guard let result = FuzzyMatcher.match(preparedQuery: preparedQuery, in: entry.searchEntry) else {
                continue
            }
            matches.append(
                makeTargetItem(
                    name: entry.name,
                    matchScore: result.score,
                    matchedRanges: result.matchedRanges
                )
            )
        }

        matches.sort { lhs, rhs in
            if lhs.matchScore != rhs.matchScore {
                return lhs.matchScore > rhs.matchScore
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        return matches
    }

    private static func makeTargetItem(
        name: String,
        matchScore: Double,
        matchedRanges: [MatchedRange]
    ) -> TargetItem {
        TargetItem(
            id: "shortcut:\(name)",
            title: name,
            subtitle: "Shortcut",
            kindHint: "Shortcut",
            icon: iconSpec,
            payload: .text(name),
            matchScore: matchScore,
            matchedRanges: matchedRanges
        )
    }

    private static func formatOutput(_ text: String, maxLength: Int = 200) -> String {
        let singleLine = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        let display = singleLine.isEmpty ? text : singleLine
        guard display.count > maxLength else { return display }
        let cutoff = display.index(display.startIndex, offsetBy: maxLength - 1)
        return String(display[..<cutoff]) + "…"
    }
}
