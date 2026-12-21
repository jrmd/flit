import Foundation
import os

/// Thread-safe registry holding all active `ActionProvider` instances and routing
/// action matching, target loading, and execution requests.
public final class ActionRegistry: Sendable {
    private struct PreparedAction: Sendable {
        let action: FlitAction
        let frecencyKey: String
        let titleEntry: PreparedSearchEntry
        let aliasEntries: [PreparedSearchEntry]
        let subtitleEntry: PreparedSearchEntry?

        init(_ action: FlitAction) {
            self.action = action
            self.frecencyKey = FrecencyStore.actionKey(action.id)
            self.titleEntry = PreparedSearchEntry(action.title)
            self.aliasEntries = action.aliases.map { PreparedSearchEntry($0) }
            self.subtitleEntry = action.subtitle.flatMap { $0.isEmpty ? nil : PreparedSearchEntry($0) }
        }
    }

    private struct Storage: Sendable {
        var providerOrder: [String] = []
        var providersByID: [String: any ActionProvider] = [:]
        var actionsByID: [String: FlitAction] = [:]
        var preparedByID: [String: PreparedAction] = [:]
        var actionOrder: [String] = []
    }

    private let storage: OSAllocatedUnfairLock<Storage>

    public init(providers: [any ActionProvider] = []) {
        self.storage = OSAllocatedUnfairLock(initialState: Storage())
        for provider in providers {
            register(provider)
        }
    }

    /// Registers a provider, replacing any existing provider with the same `id`.
    public func register(_ provider: any ActionProvider) {
        let providerID = provider.id
        let actions = provider.actions().map { $0.withProviderID(providerID) }

        storage.withLock { state in
            if state.providersByID[providerID] == nil {
                state.providerOrder.append(providerID)
            } else {
                // Remove previous actions owned by this provider before adding replacements.
                let removedIDs = Set(state.actionsByID.values.filter { $0.providerID == providerID }.map(\.id))
                for id in removedIDs {
                    state.actionsByID.removeValue(forKey: id)
                    state.preparedByID.removeValue(forKey: id)
                }
                state.actionOrder.removeAll { removedIDs.contains($0) }
            }

            state.providersByID[providerID] = provider
            for action in actions {
                if state.actionsByID[action.id] == nil {
                    state.actionOrder.append(action.id)
                }
                state.actionsByID[action.id] = action
                state.preparedByID[action.id] = PreparedAction(action)
            }
        }
    }

    /// Unregisters a provider and removes all actions it owned.
    public func unregister(providerID: String) {
        storage.withLock { state in
            state.providersByID.removeValue(forKey: providerID)
            state.providerOrder.removeAll { $0 == providerID }
            let removedIDs = Set(state.actionsByID.values.filter { $0.providerID == providerID }.map(\.id))
            for id in removedIDs {
                state.actionsByID.removeValue(forKey: id)
                state.preparedByID.removeValue(forKey: id)
            }
            state.actionOrder.removeAll { removedIDs.contains($0) }
        }
    }

    public func allProviders() -> [any ActionProvider] {
        storage.withLock { state in
            state.providerOrder.compactMap { state.providersByID[$0] }
        }
    }

    public func allActions() -> [FlitAction] {
        storage.withLock { state in
            state.actionOrder.compactMap { state.actionsByID[$0] }
        }
    }

    public func action(id: String) -> FlitAction? {
        storage.withLock { state in
            state.actionsByID[id]
        }
    }

    public func provider(withID id: String) -> (any ActionProvider)? {
        storage.withLock { state in
            state.providersByID[id]
        }
    }

    public func provider(for action: FlitAction) -> (any ActionProvider)? {
        storage.withLock { state in
            if let direct = state.providersByID[action.providerID] {
                return direct
            }
            if let canonical = state.actionsByID[action.id] {
                return state.providersByID[canonical.providerID]
            }
            return nil
        }
    }

    /// Returns fuzzy-matched actions ranked by match score, frecency, and base priority.
    /// Uses pre-indexed `PreparedSearchEntry` fields for guaranteed sub-millisecond lookups.
    /// When `query` is non-empty, also merges synchronous `provider.directActions(for:limit:)`
    /// (such as inline calculator results and direct app launches).
    public func matchActions(
        query: String,
        frecencyScores: [String: Double] = [:],
        limit: Int? = nil
    ) -> [ActionMatch] {
        let (preparedActions, providers): ([PreparedAction], [any ActionProvider]) = storage.withLock { state in
            (
                state.actionOrder.compactMap { state.preparedByID[$0] },
                state.providerOrder.compactMap { state.providersByID[$0] }
            )
        }
        let preparedQuery = FuzzyMatcher.prepareQuery(query)

        var matches: [ActionMatch] = []
        matches.reserveCapacity(preparedActions.count + 8)

        if preparedQuery.isEmpty {
            for item in preparedActions {
                let frecency = frecencyScores[item.frecencyKey] ?? 0
                let score = frecency + Double(item.action.basePriority)
                matches.append(ActionMatch(action: item.action, score: score, matchedRanges: [], matchedAlias: nil))
            }
        } else {
            var seenIDs = Set<String>()
            seenIDs.reserveCapacity(preparedActions.count + 8)

            for item in preparedActions {
                // Intentionally ignore subtitle in stage-1 action matching so descriptions like
                // Caffeinate's "Prevent system sleep" never pollute app queries such as "system s".
                guard let best = FuzzyMatcher.matchBest(
                    preparedQuery: preparedQuery,
                    title: item.titleEntry,
                    aliases: item.aliasEntries,
                    subtitle: nil
                ) else {
                    continue
                }
                let frecency = frecencyScores[item.frecencyKey] ?? 0
                // Only award tier bonus to exact/prefix title matches or exact alias matches;
                // penalize partial alias matches (e.g. "sy" -> "symbol") so direct app title
                // prefixes (e.g. "System Settings", "Safari", "Slack") always rank ahead.
                let isPartialAliasMatch = best.matchedAlias != nil && !best.result.isExact
                let isStrongActionMatch = (best.matchedTitle && (best.result.isExact || best.result.isPrefix))
                    || (best.matchedAlias != nil && best.result.isExact)
                let actionTierBonus: Double
                let priorityBonus: Double
                if isPartialAliasMatch {
                    actionTierBonus = -90.0
                    priorityBonus = 0.0
                } else {
                    actionTierBonus = isStrongActionMatch ? 120.0 : 0.0
                    priorityBonus = Double(item.action.basePriority) * 0.25
                }
                let totalScore = best.result.score + actionTierBonus + frecency * 0.45 + priorityBonus
                matches.append(
                    ActionMatch(
                        action: item.action,
                        score: totalScore,
                        matchedRanges: best.matchedTitle ? best.result.matchedRanges : [],
                        matchedAlias: best.matchedAlias
                    )
                )
                seenIDs.insert(item.action.id)
            }

            // Merge synchronous direct actions (calculator, direct app launches, etc.).
            let directLimit = limit ?? 12
            if directLimit > 0 {
                // Support "open <query>" omnibox phrase (e.g. "open system settings" -> System Settings #1).
                let openPrefixRemainder: String? = {
                    let raw = preparedQuery.raw
                    guard raw.lowercased().hasPrefix("open ") else { return nil }
                    let rem = raw.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                    return rem.isEmpty ? nil : rem
                }()

                for provider in providers {
                    let providerID = provider.id
                    let direct = provider.directActions(for: preparedQuery.raw, limit: directLimit)
                    for match in direct {
                        let action = match.action.withProviderID(providerID)
                        let isInstant = Self.isInstantResult(action)
                        let frecency = isInstant ? 0.0 : (frecencyScores[FrecencyStore.actionKey(action.id)] ?? 0)
                        let adjustedScore = isInstant ? max(match.score, 10_000.0) : (match.score + frecency * 0.45)
                        let normalized = ActionMatch(
                            action: action,
                            score: adjustedScore,
                            matchedRanges: match.matchedRanges,
                            matchedAlias: match.matchedAlias
                        )
                        if seenIDs.insert(action.id).inserted {
                            matches.append(normalized)
                        } else if let idx = matches.firstIndex(where: { $0.id == action.id }), adjustedScore > matches[idx].score {
                            matches[idx] = normalized
                        }
                    }

                    if let remainder = openPrefixRemainder {
                        let boostedDirect = provider.directActions(for: remainder, limit: directLimit)
                        for match in boostedDirect {
                            let action = match.action.withProviderID(providerID)
                            let isInstant = Self.isInstantResult(action)
                            let frecency = isInstant ? 0.0 : (frecencyScores[FrecencyStore.actionKey(action.id)] ?? 0)
                            let boostedScore = isInstant
                                ? max(match.score, 10_000.0)
                                : (match.score + 320.0 + frecency * 0.45)
                            let normalized = ActionMatch(
                                action: action,
                                score: boostedScore,
                                matchedRanges: match.matchedRanges,
                                matchedAlias: match.matchedAlias
                            )
                            if seenIDs.insert(action.id).inserted {
                                matches.append(normalized)
                            } else if let idx = matches.firstIndex(where: { $0.id == action.id }), boostedScore > matches[idx].score {
                                matches[idx] = normalized
                            }
                        }
                    }
                }
            }
        }

        matches.sort { lhs, rhs in
            let lhsInstant = Self.isInstantResult(lhs.action)
            let rhsInstant = Self.isInstantResult(rhs.action)
            if lhsInstant != rhsInstant {
                return lhsInstant
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if lhs.action.basePriority != rhs.action.basePriority {
                return lhs.action.basePriority > rhs.action.basePriority
            }
            return lhs.action.title.localizedCaseInsensitiveCompare(rhs.action.title) == .orderedAscending
        }

        if let limit, limit >= 0, matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }

    private static func isInstantResult(_ action: FlitAction) -> Bool {
        guard !action.requiresTarget, action.directPayload != nil else { return false }
        return action.kind == .calculator || action.kind == .currency || action.kind == .timeZone
    }

    /// Synchronously retrieves cached targets when the owning provider supports `targetsSync`.
    public func targetsSync(for action: FlitAction, query: String) -> [TargetItem]? {
        guard let provider = provider(for: action) else { return nil }
        return provider.targetsSync(for: action, query: query)
    }

    /// Loads candidate targets from the provider owning `action`.
    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        guard let provider = provider(for: action) else { return [] }
        return await provider.targets(for: action, query: query)
    }

    /// Loads candidate targets for a breadcrumb drill-down step from the provider owning `action`.
    public func targets(for action: FlitAction, step: PluginBreadcrumbStep?, query: String) async -> [TargetItem] {
        guard let provider = provider(for: action) else { return [] }
        return await provider.targets(for: action, step: step, query: query)
    }

    /// Dispatches execution directly to the provider owning `action`.
    public func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        guard let provider = provider(for: action) else {
            throw FlitActionError.providerNotFound(providerID: action.providerID)
        }
        if action.requiresTarget && target == nil {
            throw FlitActionError.missingTarget(actionTitle: action.title)
        }
        return try await provider.execute(action: action, target: target)
    }

    /// Dispatches execution with optional breadcrumb step and plugin form values.
    public func execute(
        action: FlitAction,
        step: PluginBreadcrumbStep?,
        target: TargetItem?,
        formValues: [String: String]?
    ) async throws -> ExecutionFeedback {
        guard let provider = provider(for: action) else {
            throw FlitActionError.providerNotFound(providerID: action.providerID)
        }
        if action.requiresTarget && target == nil && step == nil && formValues == nil {
            throw FlitActionError.missingTarget(actionTitle: action.title)
        }
        return try await provider.execute(action: action, step: step, target: target, formValues: formValues)
    }

    /// Dispatches execution of a secondary action (`⌘K`) to the provider owning `action`.
    public func executeSecondaryAction(
        _ secondary: PluginSecondaryAction,
        action: FlitAction,
        target: TargetItem
    ) async throws -> ExecutionFeedback {
        guard let provider = provider(for: action) else {
            throw FlitActionError.providerNotFound(providerID: action.providerID)
        }
        return try await provider.executeSecondaryAction(secondary, action: action, target: target)
    }
}
