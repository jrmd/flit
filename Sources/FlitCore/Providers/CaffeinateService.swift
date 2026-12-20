import Foundation
import IOKit.pwr_mgt
import os

/// Abstraction over IOKit power assertions so `CaffeinateService` can be unit tested
/// without mutating host power management state.
public protocol PowerAssertionBackend: Sendable {
    func createAssertion(type: String, name: String) throws -> UInt32
    func releaseAssertion(id: UInt32)
}

/// Real IOKit power assertion backend backed by `IOPMAssertionCreateWithName` / `IOPMAssertionRelease`.
public struct IOKitPowerAssertionBackend: PowerAssertionBackend, Sendable {
    public init() {}

    public func createAssertion(type: String, name: String) throws -> UInt32 {
        var assertionID: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            type as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            name as CFString,
            &assertionID
        )
        guard status == kIOReturnSuccess else {
            throw FlitActionError.executionFailed("Failed to create IOKit power assertion (code \(status)).")
        }
        return assertionID
    }

    public func releaseAssertion(id: UInt32) {
        IOPMAssertionRelease(id)
    }
}

/// Manages macOS idle-display and idle-system sleep assertions via IOKit,
/// supports timed expiration, publishes `CaffeinateStatus`, and exposes Flit's `Caffeinate` action.
public final class CaffeinateService: ActionProvider, Sendable {
    public static let actionID = "caffeinate"

    public static let preventDisplaySleepType = "PreventUserIdleDisplaySleep"
    public static let preventSystemSleepType = "PreventUserIdleSystemSleep"

    public static let stopDuration = CaffeinateDuration(
        id: "stop",
        title: "Stop",
        seconds: nil,
        isStopAction: true
    )

    public static let defaultDurations: [CaffeinateDuration] = [
        CaffeinateDuration(id: "indefinite", title: "Indefinitely", seconds: nil),
        CaffeinateDuration(id: "15m", title: "15 minutes", seconds: 15 * 60),
        CaffeinateDuration(id: "30m", title: "30 minutes", seconds: 30 * 60),
        CaffeinateDuration(id: "1h", title: "1 hour", seconds: 60 * 60),
        CaffeinateDuration(id: "2h", title: "2 hours", seconds: 2 * 60 * 60),
        CaffeinateDuration(id: "4h", title: "4 hours", seconds: 4 * 60 * 60)
    ]

    private struct RuntimeState: Sendable {
        var status: CaffeinateStatus = .inactive
        var activeAssertionIDs: [UInt32] = []
        var generation: UInt64 = 0
        var expirationTask: Task<Void, Never>?
        var onStatusChange: (@Sendable (CaffeinateStatus) -> Void)?
    }

    public let id: String = "CaffeinateService"
    public let assertionName: String

    private let backend: any PowerAssertionBackend
    private let nowProvider: @Sendable () -> Date
    private let sleepHandler: @Sendable (TimeInterval) async throws -> Void
    private let state: OSAllocatedUnfairLock<RuntimeState>

    public init(
        backend: any PowerAssertionBackend = IOKitPowerAssertionBackend(),
        assertionName: String = "Flit Caffeinate",
        nowProvider: @escaping @Sendable () -> Date = { .now },
        sleepHandler: (@Sendable (TimeInterval) async throws -> Void)? = nil,
        onStatusChange: (@Sendable (CaffeinateStatus) -> Void)? = nil
    ) {
        self.backend = backend
        self.assertionName = assertionName
        self.nowProvider = nowProvider
        self.sleepHandler = sleepHandler ?? { seconds in
            try await Task.sleep(for: .seconds(seconds))
        }
        var initial = RuntimeState()
        initial.onStatusChange = onStatusChange
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }

    deinit {
        let (task, assertionIDs) = state.withLock { runtime -> (Task<Void, Never>?, [UInt32]) in
            let existingTask = runtime.expirationTask
            let ids = runtime.activeAssertionIDs
            runtime.expirationTask = nil
            runtime.activeAssertionIDs = []
            runtime.status = .inactive
            return (existingTask, ids)
        }
        task?.cancel()
        for assertionID in assertionIDs {
            backend.releaseAssertion(id: assertionID)
        }
    }

    // MARK: - Status & Control

    public func status() async -> CaffeinateStatus {
        state.withLock { $0.status }
    }

    public func setOnStatusChange(_ handler: (@Sendable (CaffeinateStatus) -> Void)?) {
        state.withLock { $0.onStatusChange = handler }
    }

    /// Starts (or replaces) a Caffeinate keep-awake session.
    @discardableResult
    public func start(duration: CaffeinateDuration) async throws -> CaffeinateStatus {
        if duration.isStopAction {
            return await stop()
        }

        // Release any previous session before acquiring fresh assertions.
        let (previousTask, previousIDs) = state.withLock { runtime -> (Task<Void, Never>?, [UInt32]) in
            let task = runtime.expirationTask
            let ids = runtime.activeAssertionIDs
            runtime.expirationTask = nil
            runtime.activeAssertionIDs = []
            return (task, ids)
        }
        previousTask?.cancel()
        for assertionID in previousIDs {
            backend.releaseAssertion(id: assertionID)
        }

        let displayAssertionID = try backend.createAssertion(
            type: Self.preventDisplaySleepType,
            name: assertionName
        )

        let systemAssertionID: UInt32
        do {
            systemAssertionID = try backend.createAssertion(
                type: Self.preventSystemSleepType,
                name: assertionName
            )
        } catch {
            backend.releaseAssertion(id: displayAssertionID)
            let callback = state.withLock { runtime -> (@Sendable (CaffeinateStatus) -> Void)? in
                runtime.status = .inactive
                return runtime.onStatusChange
            }
            callback?(.inactive)
            throw error
        }

        let endsAt: Date? = duration.seconds.flatMap { seconds in
            seconds > 0 ? nowProvider().addingTimeInterval(seconds) : nil
        }
        let newStatus = CaffeinateStatus(
            isActive: true,
            endsAt: endsAt,
            label: duration.title
        )

        let (generation, callback) = state.withLock { runtime -> (UInt64, (@Sendable (CaffeinateStatus) -> Void)?) in
            runtime.generation &+= 1
            runtime.activeAssertionIDs = [displayAssertionID, systemAssertionID]
            runtime.status = newStatus
            return (runtime.generation, runtime.onStatusChange)
        }

        if let seconds = duration.seconds, seconds > 0 {
            let sleepFn = self.sleepHandler
            let timerTask = Task.detached(priority: .utility) { [weak self] in
                do {
                    try await sleepFn(seconds)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                await self.expireIfMatching(generation: generation)
            }
            state.withLock { runtime in
                if runtime.generation == generation {
                    runtime.expirationTask = timerTask
                } else {
                    timerTask.cancel()
                }
            }
        }

        callback?(newStatus)
        return newStatus
    }

    /// Stops any active Caffeinate session and releases all held IOKit power assertions.
    @discardableResult
    public func stop() async -> CaffeinateStatus {
        let (task, assertionIDs, wasActive, callback) = state.withLock { runtime -> (Task<Void, Never>?, [UInt32], Bool, (@Sendable (CaffeinateStatus) -> Void)?) in
            runtime.generation &+= 1
            let existingTask = runtime.expirationTask
            let ids = runtime.activeAssertionIDs
            let active = runtime.status.isActive
            runtime.expirationTask = nil
            runtime.activeAssertionIDs = []
            runtime.status = .inactive
            return (existingTask, ids, active, runtime.onStatusChange)
        }

        task?.cancel()
        for assertionID in assertionIDs {
            backend.releaseAssertion(id: assertionID)
        }

        if wasActive {
            callback?(.inactive)
        }
        return .inactive
    }

    private func expireIfMatching(generation: UInt64) async {
        let (assertionIDs, callback) = state.withLock { runtime -> ([UInt32], (@Sendable (CaffeinateStatus) -> Void)?) in
            guard runtime.generation == generation else {
                return ([], nil)
            }
            let ids = runtime.activeAssertionIDs
            runtime.expirationTask = nil
            runtime.activeAssertionIDs = []
            runtime.status = .inactive
            return (ids, runtime.onStatusChange)
        }

        guard !assertionIDs.isEmpty else { return }
        for assertionID in assertionIDs {
            backend.releaseAssertion(id: assertionID)
        }
        callback?(.inactive)
    }

    // MARK: - ActionProvider

    public func actions() -> [FlitAction] {
        [
            FlitAction(
                id: Self.actionID,
                title: "Caffeinate",
                aliases: ["keep awake", "awake", "coffee", "nosleep"],
                subtitle: "Prevent your Mac display and system from sleeping",
                kind: .caffeinate,
                icon: .sfSymbol(name: "cup.and.saucer.fill"),
                requiresTarget: true,
                placeholder: "Duration...",
                providerID: id,
                basePriority: 70
            )
        ]
    }

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        guard action.id == Self.actionID else { return [] }

        let currentStatus = await status()
        let orderedDurations: [CaffeinateDuration]
        if currentStatus.isActive {
            orderedDurations = [Self.stopDuration] + Self.defaultDurations
        } else {
            orderedDurations = Self.defaultDurations + [Self.stopDuration]
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [TargetItem] = []
        results.reserveCapacity(orderedDurations.count)

        for (index, duration) in orderedDurations.enumerated() {
            let subtitle: String?
            let kindHint: String
            let symbol: String
            var aliases: [String] = []

            if duration.isStopAction {
                if currentStatus.isActive {
                    let remaining = currentStatus.formattedRemaining(relativeTo: nowProvider())
                    subtitle = remaining.map { "Active (\($0) left)" } ?? "Currently active"
                    kindHint = "Active"
                } else {
                    subtitle = "Allow normal sleep"
                    kindHint = "Inactive"
                }
                symbol = "stop.circle"
                aliases = ["end", "cancel", "off", "disable"]
            } else {
                subtitle = duration.seconds == nil ? "Keep awake until stopped" : "Prevent sleep for \(duration.title)"
                kindHint = duration.seconds == nil ? "Toggle" : "Timer"
                symbol = duration.seconds == nil ? "infinity" : "timer"
                aliases = duration.id == "indefinite" ? ["forever", "always", "on"] : [duration.id]
            }

            if trimmed.isEmpty {
                results.append(
                    TargetItem(
                        id: "caffeinate:\(duration.id)",
                        title: duration.title,
                        subtitle: subtitle,
                        kindHint: kindHint,
                        icon: .sfSymbol(name: symbol),
                        payload: .caffeinateDuration(duration),
                        matchScore: Double(orderedDurations.count - index) + (duration.isStopAction && currentStatus.isActive ? 100 : 0),
                        matchedRanges: []
                    )
                )
            } else if let best = FuzzyMatcher.matchBest(
                query: trimmed,
                title: duration.title,
                aliases: aliases,
                subtitle: subtitle
            ) {
                results.append(
                    TargetItem(
                        id: "caffeinate:\(duration.id)",
                        title: duration.title,
                        subtitle: subtitle,
                        kindHint: kindHint,
                        icon: .sfSymbol(name: symbol),
                        payload: .caffeinateDuration(duration),
                        matchScore: best.result.score,
                        matchedRanges: best.matchedTitle ? best.result.matchedRanges : []
                    )
                )
            }
        }

        results.sort { lhs, rhs in
            if lhs.matchScore != rhs.matchScore {
                return lhs.matchScore > rhs.matchScore
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        return results
    }

    public func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        guard action.id == Self.actionID else {
            throw FlitActionError.actionNotFound(actionID: action.id)
        }
        guard let target else {
            throw FlitActionError.missingTarget(actionTitle: action.title)
        }
        guard case .caffeinateDuration(let duration) = target.payload else {
            throw FlitActionError.invalidPayload(expected: "caffeinateDuration")
        }

        if duration.isStopAction {
            let wasActive = await status().isActive
            await stop()
            return wasActive
                ? .success("Caffeinate stopped")
                : .info("Caffeinate is not active", shouldDismiss: true)
        }

        let newStatus = try await start(duration: duration)
        if let formatted = newStatus.formattedRemaining(relativeTo: nowProvider()), newStatus.endsAt != nil {
            return .success("Keeping Mac awake for \(formatted)")
        }
        return .success("Keeping Mac awake indefinitely")
    }
}
