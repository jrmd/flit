@preconcurrency import AppKit
import Foundation
import Observation

/// Exact 4-state Tuna / Elyx launcher capsule state machine.
public enum LauncherState: String, Sendable, Equatable, CaseIterable {
    /// 340×64 single pill while typing Action — zero dropdown visible.
    case idleAction
    /// Compact 4-row dropdown shown ONLY after typing pause (~250ms) OR pressing Down arrow.
    case actionMatches
    /// 500×64 dual pill: locked left Action pill + active right Target pill + 4-row dropdown (or rich view).
    case targetFilter
    /// Dropdown collapses leaving dual pill with highlighted Return badge ready to execute.
    case readyToRun
}

/// Main-actor observable state machine driving Flit's capsule UI, keyboard navigation,
/// rich prototype toggles, and action execution.
@MainActor
@Observable
public final class LauncherViewModel {
    // MARK: - Core Dependencies

    public let registry: ActionRegistry
    public let executor: ActionExecutor
    public let frecency: FrecencyStore

    // MARK: - Configuration

    /// Delay before auto-revealing the 4-row Action dropdown after typing stops (default ~250ms).
    public var actionMatchDelayNanoseconds: UInt64

    /// Maximum rows shown in the compact Tuna-style dropdown.
    public var maxDropdownRows: Int = 4

    /// Default presentation mode applied when entering an Emoji or Clipboard action.
    public var defaultPresentationMode: PrototypePresentationMode = .compact

    // MARK: - Observable State

    public private(set) var state: LauncherState = .idleAction

    public var actionQuery: String = "" {
        didSet {
            guard !isUpdatingProgrammatically, actionQuery != oldValue else { return }
            handleActionQueryChanged()
        }
    }

    public var targetQuery: String = "" {
        didSet {
            guard !isUpdatingProgrammatically, targetQuery != oldValue else { return }
            handleTargetQueryChanged()
        }
    }

    public private(set) var selectedAction: FlitAction?
    public private(set) var selectedTarget: TargetItem?
    public private(set) var selectedIndex: Int = 0

    public private(set) var actionMatches: [ActionMatch] = []
    public private(set) var targetMatches: [TargetItem] = []

    public var presentationMode: PrototypePresentationMode = .compact
    public var emojiCategoryFilter: EmojiCategory = .all

    public var previousFrontmostApp: NSRunningApplication?
    public var caffeinateStatus: CaffeinateStatus = .inactive
    public var caffeinateStatusProvider: (@Sendable () async -> CaffeinateStatus)?

    public private(set) var isLoadingTargets: Bool = false
    public private(set) var isExecuting: Bool = false
    public private(set) var lastFeedback: ExecutionFeedback?
    public private(set) var activeWeatherReport: WeatherReport?
    public var temperatureUnit: TemperatureUnit = .automatic
    /// Optional override for copying the active weather report summary (tests inject a recorder).
    public var weatherCopyHandler: (@Sendable (String) async -> Void)?
    /// Monotonically incremented whenever the active text field should reclaim focus immediately.
    public private(set) var focusRequestID: UInt64 = 0

    // MARK: - UI Lifecycle Callbacks

    public var onDismiss: (@MainActor () -> Void)?
    public var onRequestHideForPaste: (@MainActor () -> Void)?

    // MARK: - Private Tasks & Caches

    private var actionDebounceTask: Task<Void, Never>?
    private var targetLoadTask: Task<Void, Never>?
    private var cachedFrecencyScores: [String: Double] = [:]
    private var isUpdatingProgrammatically = false
    private var actionQueryGeneration: UInt64 = 0
    private var targetQueryGeneration: UInt64 = 0

    // MARK: - Init

    public init(
        registry: ActionRegistry,
        executor: ActionExecutor? = nil,
        frecency: FrecencyStore = FrecencyStore(),
        actionMatchDelayNanoseconds: UInt64 = 250_000_000,
        defaultPresentationMode: PrototypePresentationMode = .compact
    ) {
        self.registry = registry
        self.frecency = frecency
        self.executor = executor ?? ActionExecutor(registry: registry, frecency: frecency)
        self.actionMatchDelayNanoseconds = actionMatchDelayNanoseconds
        self.defaultPresentationMode = defaultPresentationMode
        self.presentationMode = defaultPresentationMode
    }

    // MARK: - Computed View Helpers

    /// True when the capsule renders the 500×64 dual-pill layout (locked Action + Target).
    public var isDualPill: Bool {
        state == .targetFilter || state == .readyToRun
    }

    /// True when the compact dropdown (or rich prototype surface) should be expanded.
    public var isDropdownVisible: Bool {
        state == .actionMatches || state == .targetFilter
    }

    /// True when the Return badge should render in its highlighted `badge-ready` style.
    public var isReadyBadgeHighlighted: Bool {
        state == .readyToRun
    }

    /// The active rich prototype kind when the locked action supports Emoji or Clipboard.
    public var activePrototypeKind: PrototypeKind? {
        guard isDualPill else { return nil }
        return selectedAction?.supportsRichPrototype
    }

    /// Effective presentation mode for the currently locked action.
    public var effectivePresentationMode: PrototypePresentationMode {
        activePrototypeKind != nil ? presentationMode : .compact
    }

    /// Top `maxDropdownRows` action matches displayed in the compact dropdown.
    public var visibleActionMatches: [ActionMatch] {
        Array(actionMatches.prefix(maxDropdownRows))
    }

    /// Target matches after applying `emojiCategoryFilter` (when viewing emoji targets).
    public var filteredTargetMatches: [TargetItem] {
        guard selectedAction?.supportsRichPrototype == .emoji, emojiCategoryFilter != .all else {
            return targetMatches
        }
        return targetMatches.filter { item in
            guard case .emoji(let emoji) = item.payload else { return true }
            if emojiCategoryFilter == .recent {
                let key = FrecencyStore.targetKey(actionID: selectedAction?.id ?? "", targetID: item.id)
                return (cachedFrecencyScores[key] ?? 0) > 0
            }
            return emoji.category == emojiCategoryFilter
        }
    }

    /// Visible target items returned without a hard 4-item cap so compact dropdowns can scroll smoothly
    /// while `visibleActionMatches` stays capped to `maxDropdownRows`.
    public var visibleTargetMatches: [TargetItem] {
        filteredTargetMatches
    }

    /// Currently highlighted action match when in `.actionMatches` (or best match when in `.idleAction`).
    public var highlightedActionMatch: ActionMatch? {
        let visible = visibleActionMatches
        if visible.indices.contains(selectedIndex) {
            return visible[selectedIndex]
        }
        return visible.first
    }

    /// Currently highlighted target item in `.targetFilter`, or locked `selectedTarget` in `.readyToRun`.
    public var highlightedTarget: TargetItem? {
        if state == .readyToRun {
            return selectedTarget
        }
        let visible = visibleTargetMatches
        if visible.indices.contains(selectedIndex) {
            return visible[selectedIndex]
        }
        return visible.first
    }

    /// Convenience placeholder for the active right-hand Target pill.
    public var targetPlaceholder: String {
        selectedAction?.placeholder ?? "Search..."
    }

    // MARK: - Panel Lifecycle

    /// Prepares the launcher immediately before showing the floating panel.
    public func prepareToShow(previousApp: NSRunningApplication?) {
        cancelTasks()
        previousFrontmostApp = previousApp
        lastFeedback = nil
        activeWeatherReport = nil
        isExecuting = false
        isUpdatingProgrammatically = true
        actionQuery = ""
        targetQuery = ""
        isUpdatingProgrammatically = false
        selectedAction = nil
        selectedTarget = nil
        selectedIndex = 0
        actionMatches = []
        targetMatches = []
        emojiCategoryFilter = .all
        presentationMode = defaultPresentationMode
        state = .idleAction
        focusRequestID &+= 1

        Task { [weak self] in
            await self?.refreshFrecencyCache()
            await self?.refreshCaffeinateStatus()
        }
    }

    /// Resets transient search state after the panel is dismissed.
    public func resetForDismiss() {
        cancelTasks()
        isUpdatingProgrammatically = true
        actionQuery = ""
        targetQuery = ""
        isUpdatingProgrammatically = false
        selectedAction = nil
        selectedTarget = nil
        selectedIndex = 0
        actionMatches = []
        targetMatches = []
        lastFeedback = nil
        activeWeatherReport = nil
        emojiCategoryFilter = .all
        state = .idleAction
    }

    public func refreshFrecencyCache() async {
        cachedFrecencyScores = await frecency.allScores(at: .now)
    }

    public func refreshCaffeinateStatus() async {
        guard let provider = caffeinateStatusProvider else { return }
        caffeinateStatus = await provider()
    }

    // MARK: - Keyboard Commands

    /// Moves selection down. From `.idleAction`, immediately reveals the compact 4-row dropdown.
    public func moveSelectionDown() {
        switch state {
        case .idleAction:
            cancelActionDebounce()
            refreshMatchesNow()
            selectedIndex = 0
            state = .actionMatches
        case .actionMatches:
            let count = visibleActionMatches.count
            guard count > 0 else { return }
            selectedIndex = min(selectedIndex + 1, count - 1)
        case .targetFilter:
            let count = visibleTargetMatches.count
            guard count > 0 else { return }
            selectedIndex = min(selectedIndex + 1, count - 1)
        case .readyToRun:
            if selectedAction?.requiresTarget == true {
                lastFeedback = nil
                activeWeatherReport = nil
                state = .targetFilter
                focusRequestID &+= 1
            }
        }
    }

    /// Moves selection up within the active dropdown list.
    public func moveSelectionUp() {
        switch state {
        case .idleAction:
            break
        case .actionMatches, .targetFilter:
            selectedIndex = max(0, selectedIndex - 1)
        case .readyToRun:
            if selectedAction?.requiresTarget == true {
                lastFeedback = nil
                activeWeatherReport = nil
                state = .targetFilter
                focusRequestID &+= 1
            }
        }
    }

    /// Moves selection by an arbitrary delta (useful for multi-column Emoji grid arrow navigation).
    public func moveSelection(by delta: Int) {
        let count: Int
        switch state {
        case .actionMatches:
            count = visibleActionMatches.count
        case .targetFilter:
            count = visibleTargetMatches.count
        case .idleAction:
            if delta > 0 { moveSelectionDown() }
            return
        case .readyToRun:
            return
        }
        guard count > 0 else { return }
        selectedIndex = min(max(0, selectedIndex + delta), count - 1)
    }

    /// Handles `Tab`: locks selected action into the Target pill (or readies standalone action),
    /// or locks the highlighted target into `.readyToRun`.
    public func handleTab() {
        switch state {
        case .idleAction, .actionMatches:
            cancelActionDebounce()
            if actionMatches.isEmpty {
                refreshMatchesNow()
            }
            guard let match = highlightedActionMatch else { return }
            lockAction(match.action)
        case .targetFilter:
            guard let target = highlightedTarget else { return }
            lockTarget(target)
        case .readyToRun:
            break
        }
    }

    /// Handles `Backspace` when the Target query is empty (or in `.readyToRun`):
    /// - In `.targetFilter` with empty target query: unlocks back to Action editing.
    /// - In `.readyToRun` with a target-requiring action: steps back to `.targetFilter` keeping `targetQuery` editable.
    /// - In `.readyToRun` with a standalone action: unlocks back to Action editing.
    public func handleBackspaceOnEmptyTarget() {
        switch state {
        case .targetFilter:
            guard targetQuery.isEmpty else { return }
            unlockTargetToAction()
        case .readyToRun:
            if let action = selectedAction, action.requiresTarget {
                lastFeedback = nil
                activeWeatherReport = nil
                selectedTarget = nil
                state = .targetFilter
                focusRequestID &+= 1
                scheduleTargetReload(query: targetQuery)
            } else {
                unlockTargetToAction()
            }
        case .idleAction, .actionMatches:
            break
        }
    }

    /// Handles `Command+G`: toggles between `.compact` (4-row Tuna dropdown) and `.rich` prototype mode.
    public func togglePresentationMode() {
        presentationMode = presentationMode.toggled
        clampSelectedTargetIndex()
    }

    /// Sets a specific presentation mode explicitly.
    public func setPresentationMode(_ mode: PrototypePresentationMode) {
        guard presentationMode != mode else { return }
        presentationMode = mode
        clampSelectedTargetIndex()
    }

    private func clampSelectedTargetIndex() {
        let count = visibleTargetMatches.count
        if count == 0 {
            selectedIndex = 0
        } else if selectedIndex >= count {
            selectedIndex = count - 1
        }
    }

    /// Updates the Emoji category filter tab and resets selection to index 0.
    public func setEmojiCategory(_ category: EmojiCategory) {
        emojiCategoryFilter = category
        selectedIndex = 0
    }

    /// Toggles the active temperature unit between Celsius and Fahrenheit (`⌘U`).
    public func toggleTemperatureUnit() {
        temperatureUnit = temperatureUnit.toggled
    }

    /// Copies the currently displayed weather summary, clears the card, and dismisses the panel.
    @discardableResult
    public func copyActiveWeatherSummary() async -> ExecutionFeedback? {
        guard let report = activeWeatherReport else { return nil }
        let summary = report.summaryText(unit: temperatureUnit)
        if let weatherCopyHandler {
            await weatherCopyHandler(summary)
        } else {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(summary, forType: .string)
            pasteboard.addTypes([ClipboardStore.selfWrittenPasteboardType], owner: nil)
            pasteboard.setString("weather", forType: ClipboardStore.selfWrittenPasteboardType)
        }
        let feedback = ExecutionFeedback.success("Copied weather for \(report.locationName)", shouldDismiss: true)
        lastFeedback = feedback
        activeWeatherReport = nil
        onDismiss?()
        return feedback
    }

    /// Handles `Return`: locks a target-requiring action if still in stage 1, otherwise executes.
    @discardableResult
    public func handleReturn() async -> ExecutionFeedback? {
        if activeWeatherReport != nil {
            return await copyActiveWeatherSummary()
        }

        switch state {
        case .idleAction:
            cancelActionDebounce()
            if actionMatches.isEmpty {
                refreshMatchesNow()
            }
            guard let match = highlightedActionMatch else { return nil }
            if match.action.requiresTarget {
                lockAction(match.action)
                return nil
            }
            return await executeAction(match.action, target: nil)

        case .actionMatches:
            guard let match = highlightedActionMatch else { return nil }
            if match.action.requiresTarget {
                lockAction(match.action)
                return nil
            }
            return await executeAction(match.action, target: nil)

        case .targetFilter:
            guard let action = selectedAction else { return nil }
            if action.requiresTarget {
                guard let target = highlightedTarget else { return nil }
                return await executeAction(action, target: target)
            }
            return await executeAction(action, target: nil)

        case .readyToRun:
            guard let action = selectedAction else { return nil }
            return await executeAction(action, target: action.requiresTarget ? selectedTarget : nil)
        }
    }

    /// Handles `Escape`:
    /// 1. Collapses dropdown first (`.actionMatches` -> `.idleAction`)
    /// 2. Unlocks target back to Action editing (`.targetFilter` / `.readyToRun` -> `.idleAction`)
    /// 3. Dismisses panel (`.idleAction` -> `onDismiss?()`)
    public func handleEscape() {
        if activeWeatherReport != nil {
            lastFeedback = nil
            activeWeatherReport = nil
            selectedTarget = nil
            state = .targetFilter
            focusRequestID &+= 1
            scheduleTargetReload(query: targetQuery)
            return
        }

        switch state {
        case .actionMatches:
            cancelActionDebounce()
            lastFeedback = nil
            selectedIndex = 0
            state = .idleAction
        case .targetFilter, .readyToRun:
            unlockTargetToAction()
        case .idleAction:
            onDismiss?()
        }
    }

    // MARK: - Direct Selection Actions (Mouse / Touch)

    public func selectAction(_ match: ActionMatch) {
        cancelActionDebounce()
        lockAction(match.action)
    }

    public func lockAction(_ action: FlitAction) {
        cancelActionDebounce()
        lastFeedback = nil
        selectedAction = action
        selectedTarget = nil
        selectedIndex = 0
        emojiCategoryFilter = .all
        presentationMode = action.supportsRichPrototype != nil ? defaultPresentationMode : .compact

        isUpdatingProgrammatically = true
        actionQuery = action.title
        targetQuery = ""
        isUpdatingProgrammatically = false

        if action.requiresTarget {
            state = .targetFilter
            focusRequestID &+= 1
            scheduleTargetReload(query: "")
        } else {
            cancelTargetLoad()
            targetMatches = []
            state = .readyToRun
            focusRequestID &+= 1
        }
    }

    public func lockTarget(_ target: TargetItem) {
        cancelTargetLoad()
        lastFeedback = nil
        selectedTarget = target
        isUpdatingProgrammatically = true
        targetQuery = target.title
        isUpdatingProgrammatically = false
        state = .readyToRun
    }

    public func selectTarget(_ target: TargetItem, executeImmediately: Bool = false) {
        if let idx = visibleTargetMatches.firstIndex(where: { $0.id == target.id }) {
            selectedIndex = idx
        }
        if executeImmediately, let action = selectedAction {
            Task { [weak self] in
                await self?.executeAction(action, target: target)
            }
        } else {
            lockTarget(target)
        }
    }

    /// Unlocks the dual pill back to the single Action pill while keeping `actionQuery` editable.
    public func unlockTargetToAction() {
        cancelTargetLoad()
        selectedAction = nil
        selectedTarget = nil
        targetMatches = []
        selectedIndex = 0
        lastFeedback = nil
        activeWeatherReport = nil
        emojiCategoryFilter = .all
        presentationMode = defaultPresentationMode
        state = .idleAction
        focusRequestID &+= 1
        refreshMatchesNow()
    }

    // MARK: - Matching & Target Loading

    /// Immediately computes `actionMatches` from `registry` + cached frecency scores.
    public func refreshMatchesNow() {
        actionMatches = registry.matchActions(query: actionQuery, frecencyScores: cachedFrecencyScores)
        if actionMatches.isEmpty {
            selectedIndex = 0
        } else if selectedIndex >= visibleActionMatches.count {
            selectedIndex = 0
        }
    }

    /// Awaitable target reload for deterministic testing and immediate refresh needs.
    public func reloadTargetsNow() async {
        guard let action = selectedAction, action.requiresTarget else {
            targetMatches = []
            isLoadingTargets = false
            return
        }
        targetQueryGeneration &+= 1
        let generation = targetQueryGeneration
        let query = targetQuery

        if let syncItems = registry.targetsSync(for: action, query: query) {
            targetMatches = rankTargets(syncItems, actionID: action.id, query: query)
            isLoadingTargets = false
            clampSelectedTargetIndex()
            return
        }

        isLoadingTargets = true

        let items = await registry.targets(for: action, query: query)
        guard generation == targetQueryGeneration, !Task.isCancelled else { return }

        targetMatches = rankTargets(items, actionID: action.id, query: query)
        isLoadingTargets = false
        clampSelectedTargetIndex()
    }

    // MARK: - Execution

    @discardableResult
    public func executeAction(_ action: FlitAction, target: TargetItem?) async -> ExecutionFeedback? {
        guard !isExecuting else { return nil }
        isExecuting = true
        defer { isExecuting = false }
        lastFeedback = nil

        do {
            let feedback = try await executor.execute(
                action: action,
                target: target,
                previousFrontmostApp: previousFrontmostApp,
                onRequestHideForPaste: onRequestHideForPaste
            )
            if let report = feedback.weatherReport {
                lastFeedback = nil
                activeWeatherReport = report
                selectedTarget = target
                state = .readyToRun
                return feedback
            }
            lastFeedback = feedback
            await refreshFrecencyCache()
            if action.kind == .caffeinate {
                await refreshCaffeinateStatus()
            }
            if feedback.shouldDismiss {
                onDismiss?()
            }
            return feedback
        } catch {
            let feedback = ExecutionFeedback.error(error.localizedDescription, shouldDismiss: false)
            lastFeedback = feedback
            return feedback
        }
    }

    // MARK: - Private Handlers

    private func handleActionQueryChanged() {
        cancelActionDebounce()
        lastFeedback = nil
        actionQueryGeneration &+= 1
        let generation = actionQueryGeneration

        // Clear immediately when query becomes empty.
        let trimmed = actionQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            actionMatches = []
            selectedIndex = 0
            state = .idleAction
            return
        }

        // Update top match / autocomplete synchronously on keystroke (<1ms) with zero delay.
        // Only the `idleAction` -> `actionMatches` dropdown reveal waits for the typing pause (or Down arrow).
        refreshMatchesNow()
        selectedIndex = 0

        if state == .actionMatches {
            return
        }

        let delay = actionMatchDelayNanoseconds
        actionDebounceTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled, let self, self.actionQueryGeneration == generation else { return }
            if !self.isDualPill {
                self.state = .actionMatches
            }
        }
    }

    private func handleTargetQueryChanged() {
        guard let action = selectedAction, action.requiresTarget else { return }
        lastFeedback = nil
        activeWeatherReport = nil
        if state == .readyToRun {
            selectedTarget = nil
            state = .targetFilter
        }
        selectedIndex = 0
        scheduleTargetReload(query: targetQuery)
    }

    private func scheduleTargetReload(query: String) {
        cancelTargetLoad()
        guard let action = selectedAction, action.requiresTarget else { return }
        targetQueryGeneration &+= 1
        let generation = targetQueryGeneration

        // Synchronous fast path eliminates 1-frame stale results when providers have cached snapshots.
        if let syncItems = registry.targetsSync(for: action, query: query) {
            targetMatches = rankTargets(syncItems, actionID: action.id, query: query)
            isLoadingTargets = false
            selectedIndex = 0
            return
        }

        isLoadingTargets = true

        targetLoadTask = Task { [weak self] in
            guard let self else { return }
            let items = await self.registry.targets(for: action, query: query)
            guard !Task.isCancelled, self.targetQueryGeneration == generation else { return }
            self.targetMatches = self.rankTargets(items, actionID: action.id, query: query)
            self.isLoadingTargets = false
            self.selectedIndex = 0
        }
    }

    private func rankTargets(_ items: [TargetItem], actionID: String, query: String) -> [TargetItem] {
        let preparedQuery = FuzzyMatcher.prepareQuery(query)
        var ranked: [TargetItem] = items
        for idx in ranked.indices {
            let frecencyBoost = cachedFrecencyScores[FrecencyStore.targetKey(actionID: actionID, targetID: ranked[idx].id)] ?? 0
            if preparedQuery.isEmpty {
                ranked[idx].matchScore += frecencyBoost * 0.6
            } else if ranked[idx].matchedRanges.isEmpty {
                if let match = FuzzyMatcher.match(preparedQuery: preparedQuery, in: PreparedSearchEntry(ranked[idx].title)) {
                    ranked[idx].matchScore = max(ranked[idx].matchScore, match.score) + frecencyBoost * 0.35
                    ranked[idx].matchedRanges = match.matchedRanges
                } else {
                    ranked[idx].matchScore += frecencyBoost * 0.35
                }
            } else {
                ranked[idx].matchScore += frecencyBoost * 0.35
            }
        }

        // Preserve provider order when scores are equal (e.g. clipboard chronological order or curated emoji order).
        return ranked.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.matchScore != rhs.element.matchScore {
                    return lhs.element.matchScore > rhs.element.matchScore
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private func cancelActionDebounce() {
        actionDebounceTask?.cancel()
        actionDebounceTask = nil
    }

    private func cancelTargetLoad() {
        targetLoadTask?.cancel()
        targetLoadTask = nil
    }

    private func cancelTasks() {
        cancelActionDebounce()
        cancelTargetLoad()
    }
}
