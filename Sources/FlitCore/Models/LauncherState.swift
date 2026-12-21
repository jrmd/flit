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

    // MARK: - Plugin Drill-Down & Native UI State

    public private(set) var breadcrumbStack: [PluginBreadcrumbStep] = []
    public private(set) var activePluginDetail: PluginDetailSpec?
    public private(set) var activePluginForm: PluginFormSpec?
    public private(set) var isSecondaryActionsOpen: Bool = false
    public private(set) var secondaryActions: [PluginSecondaryAction] = []
    public private(set) var secondaryActionIndex: Int = 0

    /// Monotonically incremented whenever the active text field should reclaim focus immediately.
    public private(set) var focusRequestID: UInt64 = 0

    // MARK: - UI Lifecycle Callbacks

    public var onDismiss: (@MainActor () -> Void)?
    public var onRequestHideForPaste: (@MainActor () -> Void)?
    public var onRequestPluginSetup: (@MainActor (String) -> Void)?

    // MARK: - Private Tasks & Caches

    private var actionDebounceTask: Task<Void, Never>?
    private var targetLoadTask: Task<Void, Never>?
    private var cachedFrecencyScores: [String: Double] = [:]
    private var isUpdatingProgrammatically = false
    private var actionQueryGeneration: UInt64 = 0
    private var targetQueryGeneration: UInt64 = 0
    private var openedDirectlyToAction: Bool = false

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

    /// Current top step in the plugin breadcrumb drill-down stack, if any.
    public var currentBreadcrumbStep: PluginBreadcrumbStep? {
        breadcrumbStack.last
    }

    /// Breadcrumb trail label (e.g. `"Obsidian › Search Notes"`) when drilled down,
    /// otherwise the locked action title.
    public var breadcrumbDisplayTitle: String {
        guard !breadcrumbStack.isEmpty else {
            return selectedAction?.title ?? ""
        }
        var parts: [String] = []
        if let actionTitle = selectedAction?.title, !actionTitle.isEmpty {
            parts.append(actionTitle)
        }
        for step in breadcrumbStack where !step.title.isEmpty {
            parts.append(step.title)
        }
        return parts.joined(separator: " › ")
    }

    /// Secondary (`⌘K`) actions available for the open plugin detail view or highlighted plugin target.
    public var activeTargetSecondaryActions: [PluginSecondaryAction] {
        if let detail = activePluginDetail {
            return detail.actions
        }
        if case .pluginItem(let payload) = highlightedTarget?.payload {
            return payload.secondaryActions
        }
        return []
    }

    /// Preview metadata for the currently highlighted plugin target, when available.
    public var activeTargetPreview: PluginPreviewSpec? {
        if case .pluginItem(let payload) = highlightedTarget?.payload {
            return payload.preview
        }
        return nil
    }

    /// True when the active target filter view should render the side-by-side preview split layout.
    public var activeTargetUsesPreviewSplit: Bool {
        guard state == .targetFilter, activePluginDetail == nil, activePluginForm == nil else {
            return false
        }
        if activeTargetPreview != nil {
            return true
        }
        return visibleTargetMatches.contains { item in
            if case .pluginItem(let payload) = item.payload {
                return payload.preview != nil
            }
            return false
        }
    }

    /// Convenience placeholder for the active right-hand Target pill.
    public var targetPlaceholder: String {
        if let stepPlaceholder = currentBreadcrumbStep?.placeholder, !stepPlaceholder.isEmpty {
            return stepPlaceholder
        }
        return selectedAction?.placeholder ?? "Search..."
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
        resetPluginUIState()
        openedDirectlyToAction = false
        emojiCategoryFilter = .all
        presentationMode = defaultPresentationMode
        state = .idleAction
        focusRequestID &+= 1

        Task { [weak self] in
            await self?.refreshFrecencyCache()
            await self?.refreshCaffeinateStatus()
        }
    }

    /// Prepares the launcher and immediately locks a specific action (e.g. Clipboard or Emojis)
    /// so dedicated global shortcuts land straight inside its target picker.
    public func prepareToShowAction(id actionID: String, previousApp: NSRunningApplication?) {
        prepareToShow(previousApp: previousApp)
        if let action = registry.action(id: actionID) {
            openedDirectlyToAction = true
            lockAction(action)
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
        resetPluginUIState()
        openedDirectlyToAction = false
        emojiCategoryFilter = .all
        state = .idleAction
    }

    /// Pauses pending debounced transitions when hiding the panel without clearing user state.
    public func pauseForHide() {
        cancelActionDebounce()
    }

    /// Restores focus and refreshes background caches when re-showing a preserved panel state.
    public func resumeOnShow(previousApp: NSRunningApplication?) {
        previousFrontmostApp = previousApp
        if lastFeedback?.shouldDismiss == true {
            lastFeedback = nil
        }
        focusRequestID &+= 1

        Task { [weak self] in
            await self?.refreshFrecencyCache()
            await self?.refreshCaffeinateStatus()
        }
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
        if isSecondaryActionsOpen {
            moveSecondaryActionSelection(by: 1)
            return
        }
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
            if selectedAction?.requiresTarget == true || currentBreadcrumbStep != nil {
                lastFeedback = nil
                activeWeatherReport = nil
                state = .targetFilter
                focusRequestID &+= 1
            }
        }
    }

    /// Moves selection up within the active dropdown list.
    public func moveSelectionUp() {
        if isSecondaryActionsOpen {
            moveSecondaryActionSelection(by: -1)
            return
        }
        switch state {
        case .idleAction:
            break
        case .actionMatches, .targetFilter:
            selectedIndex = max(0, selectedIndex - 1)
        case .readyToRun:
            if selectedAction?.requiresTarget == true || currentBreadcrumbStep != nil {
                lastFeedback = nil
                activeWeatherReport = nil
                state = .targetFilter
                focusRequestID &+= 1
            }
        }
    }

    /// Moves selection by an arbitrary delta (useful for multi-column Emoji grid arrow navigation).
    public func moveSelection(by delta: Int) {
        if isSecondaryActionsOpen {
            moveSecondaryActionSelection(by: delta)
            return
        }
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
    /// pushes a plugin breadcrumb step / opens a plugin form, or locks the highlighted target into `.readyToRun`.
    public func handleTab() {
        if isSecondaryActionsOpen || activePluginForm != nil || activePluginDetail != nil {
            return
        }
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
            if case .pluginItem(let payload) = target.payload {
                if let step = makeBreadcrumbStep(from: payload, target: target) {
                    pushBreadcrumbStep(step)
                    return
                }
                if let form = payload.form {
                    openPluginForm(form, target: target)
                    return
                }
            }
            lockTarget(target)
        case .readyToRun:
            break
        }
    }

    /// Handles `Backspace` when the Target query is empty (or in `.readyToRun`):
    /// - Closes the secondary actions popover if open.
    /// - In `.targetFilter` with empty target query: pops a breadcrumb step if stacked, otherwise unlocks back to Action editing.
    /// - In `.readyToRun` with a target-requiring action (or active breadcrumb step): steps back to `.targetFilter` keeping `targetQuery` editable.
    /// - In `.readyToRun` with a standalone action: unlocks back to Action editing.
    public func handleBackspaceOnEmptyTarget() {
        if isSecondaryActionsOpen {
            closeSecondaryActions()
            return
        }
        switch state {
        case .targetFilter:
            guard targetQuery.isEmpty else { return }
            if popBreadcrumbStep() {
                return
            }
            unlockTargetToAction()
        case .readyToRun:
            if let action = selectedAction, (action.requiresTarget || currentBreadcrumbStep != nil) {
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

    // MARK: - Plugin Breadcrumb & Secondary Action Commands

    /// Pushes a plugin drill-down step onto `breadcrumbStack` and reloads targets for the new step.
    public func pushBreadcrumbStep(_ step: PluginBreadcrumbStep) {
        cancelTargetLoad()
        breadcrumbStack.append(step)
        isUpdatingProgrammatically = true
        targetQuery = ""
        isUpdatingProgrammatically = false
        selectedIndex = 0
        selectedTarget = nil
        targetMatches = []
        lastFeedback = nil
        activeWeatherReport = nil
        activePluginDetail = nil
        activePluginForm = nil
        closeSecondaryActions()
        state = .targetFilter
        focusRequestID &+= 1
        scheduleTargetReload(query: "")
    }

    /// Pops the top plugin breadcrumb step, returning `true` when a step was popped.
    @discardableResult
    public func popBreadcrumbStep() -> Bool {
        guard !breadcrumbStack.isEmpty else { return false }
        cancelTargetLoad()
        breadcrumbStack.removeLast()
        isUpdatingProgrammatically = true
        targetQuery = ""
        isUpdatingProgrammatically = false
        selectedIndex = 0
        selectedTarget = nil
        targetMatches = []
        lastFeedback = nil
        activeWeatherReport = nil
        activePluginDetail = nil
        activePluginForm = nil
        closeSecondaryActions()
        state = .targetFilter
        focusRequestID &+= 1
        scheduleTargetReload(query: "")
        return true
    }

    /// Toggles the `⌘K` secondary actions popover populated from `activeTargetSecondaryActions`.
    public func toggleSecondaryActions() {
        if isSecondaryActionsOpen {
            closeSecondaryActions()
            return
        }
        let actions = activeTargetSecondaryActions
        guard !actions.isEmpty else { return }
        secondaryActions = actions
        secondaryActionIndex = 0
        isSecondaryActionsOpen = true
    }

    /// Moves selection inside the open secondary actions popover.
    public func moveSecondaryActionSelection(by delta: Int) {
        guard isSecondaryActionsOpen, !secondaryActions.isEmpty else { return }
        secondaryActionIndex = min(max(0, secondaryActionIndex + delta), secondaryActions.count - 1)
    }

    /// Executes the currently highlighted secondary action and closes the popover.
    @discardableResult
    public func executeSelectedSecondaryAction() async -> ExecutionFeedback? {
        guard isSecondaryActionsOpen, secondaryActions.indices.contains(secondaryActionIndex) else {
            return nil
        }
        let secondary = secondaryActions[secondaryActionIndex]
        closeSecondaryActions()
        return await executeSecondaryAction(secondary)
    }

    /// Executes an explicit secondary action against the active plugin target or detail view.
    @discardableResult
    public func executeSecondaryAction(_ secondary: PluginSecondaryAction) async -> ExecutionFeedback? {
        guard !isExecuting, let action = selectedAction else { return nil }
        closeSecondaryActions()
        guard let target = selectedTarget ?? highlightedTarget ?? makeDetailFallbackTarget(action: action) else {
            return nil
        }

        isExecuting = true
        defer { isExecuting = false }
        lastFeedback = nil

        do {
            let feedback = try await registry.executeSecondaryAction(secondary, action: action, target: target)
            if feedback.kind != .error && feedback.requiresPluginSetupID == nil {
                await frecency.record(key: FrecencyStore.actionKey(action.id), at: .now)
                await refreshFrecencyCache()
            }
            return applyExecutionFeedback(feedback, target: target)
        } catch {
            let feedback = ExecutionFeedback.error(error.localizedDescription, shouldDismiss: false)
            lastFeedback = feedback
            return feedback
        }
    }

    /// Submits the currently active plugin form to the owning provider.
    @discardableResult
    public func submitPluginForm(values: [String: String]) async -> ExecutionFeedback? {
        guard !isExecuting, let action = selectedAction, let form = activePluginForm else {
            return nil
        }

        let target = selectedTarget
        let pluginID: String = {
            if let currentID = currentBreadcrumbStep?.pluginID, !currentID.isEmpty {
                return currentID
            }
            if case .pluginItem(let payload) = target?.payload, !payload.pluginID.isEmpty {
                return payload.pluginID
            }
            return action.providerID
        }()

        let submitStep: PluginBreadcrumbStep? = form.submitStepID.isEmpty
            ? currentBreadcrumbStep
            : PluginBreadcrumbStep(
                pluginID: pluginID,
                actionID: action.id,
                stepID: form.submitStepID,
                title: form.title,
                placeholder: currentBreadcrumbStep?.placeholder ?? action.placeholder,
                icon: action.icon
            )

        isExecuting = true
        defer { isExecuting = false }
        lastFeedback = nil

        do {
            let feedback = try await registry.execute(
                action: action,
                step: submitStep,
                target: target,
                formValues: values
            )
            if feedback.kind != .error && feedback.requiresPluginSetupID == nil {
                if feedback.pluginForm == nil {
                    activePluginForm = nil
                }
                await frecency.record(key: FrecencyStore.actionKey(action.id), at: .now)
                if let target {
                    await frecency.record(key: FrecencyStore.targetKey(actionID: action.id, targetID: target.id), at: .now)
                }
                await refreshFrecencyCache()
            }
            return applyExecutionFeedback(feedback, target: target)
        } catch {
            let feedback = ExecutionFeedback.error(error.localizedDescription, shouldDismiss: false)
            lastFeedback = feedback
            return feedback
        }
    }

    /// Handles `Return`: executes secondary action, plugin detail primary action, drills down or opens
    /// a plugin form, locks a target-requiring action if still in stage 1, or executes.
    @discardableResult
    public func handleReturn() async -> ExecutionFeedback? {
        if isSecondaryActionsOpen {
            return await executeSelectedSecondaryAction()
        }

        if let detail = activePluginDetail {
            if let primary = detail.actions.first {
                return await executeSecondaryAction(primary)
            }
            activePluginDetail = nil
            lastFeedback = nil
            focusRequestID &+= 1
            return nil
        }

        if activePluginForm != nil {
            return nil
        }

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
            if action.requiresTarget || currentBreadcrumbStep != nil {
                guard let target = highlightedTarget else { return nil }
                if case .pluginItem(let payload) = target.payload {
                    if let step = makeBreadcrumbStep(from: payload, target: target) {
                        pushBreadcrumbStep(step)
                        return nil
                    }
                    if let form = payload.form {
                        openPluginForm(form, target: target)
                        return nil
                    }
                }
                return await executeAction(action, target: target)
            }
            return await executeAction(action, target: nil)

        case .readyToRun:
            guard let action = selectedAction else { return nil }
            return await executeAction(action, target: (action.requiresTarget || currentBreadcrumbStep != nil) ? selectedTarget : nil)
        }
    }

    /// Handles `Escape`:
    /// 1. Closes secondary actions popover
    /// 2. Dismisses active plugin form
    /// 3. Dismisses active plugin detail view
    /// 4. Dismisses active weather report card
    /// 5. Pops plugin breadcrumb step
    /// 6. Collapses dropdown (`.actionMatches` -> `.idleAction`), unlocks target (`.targetFilter`/`.readyToRun` -> `.idleAction`), or dismisses panel (`.idleAction`).
    public func handleEscape() {
        if isSecondaryActionsOpen {
            closeSecondaryActions()
            return
        }

        if activePluginForm != nil {
            activePluginForm = nil
            lastFeedback = nil
            focusRequestID &+= 1
            return
        }

        if activePluginDetail != nil {
            activePluginDetail = nil
            lastFeedback = nil
            focusRequestID &+= 1
            return
        }

        if activeWeatherReport != nil {
            lastFeedback = nil
            activeWeatherReport = nil
            selectedTarget = nil
            state = .targetFilter
            focusRequestID &+= 1
            scheduleTargetReload(query: targetQuery)
            return
        }

        if popBreadcrumbStep() {
            return
        }

        switch state {
        case .actionMatches:
            cancelActionDebounce()
            lastFeedback = nil
            selectedIndex = 0
            state = .idleAction
        case .targetFilter, .readyToRun:
            if openedDirectlyToAction {
                onDismiss?()
            } else {
                unlockTargetToAction()
            }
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
        resetPluginUIState()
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
            if case .pluginItem(let payload) = target.payload {
                if let step = makeBreadcrumbStep(from: payload, target: target) {
                    pushBreadcrumbStep(step)
                    return
                }
                if let form = payload.form {
                    openPluginForm(form, target: target)
                    return
                }
            }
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
        resetPluginUIState()
        openedDirectlyToAction = false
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
        guard let action = selectedAction, (action.requiresTarget || currentBreadcrumbStep != nil) else {
            targetMatches = []
            isLoadingTargets = false
            return
        }
        targetQueryGeneration &+= 1
        let generation = targetQueryGeneration
        let query = targetQuery
        let step = currentBreadcrumbStep

        if step == nil, let syncItems = registry.targetsSync(for: action, query: query) {
            targetMatches = rankTargets(syncItems, actionID: action.id, query: query)
            isLoadingTargets = false
            clampSelectedTargetIndex()
            return
        }

        isLoadingTargets = true

        let items: [TargetItem]
        if let step {
            items = await registry.targets(for: action, step: step, query: query)
        } else {
            items = await registry.targets(for: action, query: query)
        }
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
        let step = currentBreadcrumbStep

        do {
            let feedback: ExecutionFeedback
            if let step {
                feedback = try await registry.execute(
                    action: action,
                    step: step,
                    target: target,
                    formValues: nil
                )
                if feedback.kind != .error && feedback.requiresPluginSetupID == nil {
                    await frecency.record(key: FrecencyStore.actionKey(action.id), at: .now)
                    if let target {
                        await frecency.record(key: FrecencyStore.targetKey(actionID: action.id, targetID: target.id), at: .now)
                    }
                }
            } else {
                feedback = try await executor.execute(
                    action: action,
                    target: target,
                    previousFrontmostApp: previousFrontmostApp,
                    onRequestHideForPaste: onRequestHideForPaste
                )
            }

            if feedback.weatherReport == nil {
                await refreshFrecencyCache()
                if action.kind == .caffeinate {
                    await refreshCaffeinateStatus()
                }
            }
            return applyExecutionFeedback(feedback, target: target)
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
        guard let action = selectedAction, (action.requiresTarget || currentBreadcrumbStep != nil) else { return }
        lastFeedback = nil
        activeWeatherReport = nil
        closeSecondaryActions()
        if state == .readyToRun {
            selectedTarget = nil
            state = .targetFilter
        }
        selectedIndex = 0
        scheduleTargetReload(query: targetQuery)
    }

    private func scheduleTargetReload(query: String) {
        cancelTargetLoad()
        guard let action = selectedAction, (action.requiresTarget || currentBreadcrumbStep != nil) else { return }
        targetQueryGeneration &+= 1
        let generation = targetQueryGeneration
        let step = currentBreadcrumbStep

        // Synchronous fast path eliminates 1-frame stale results when providers have cached snapshots.
        if step == nil, let syncItems = registry.targetsSync(for: action, query: query) {
            targetMatches = rankTargets(syncItems, actionID: action.id, query: query)
            isLoadingTargets = false
            selectedIndex = 0
            return
        }

        isLoadingTargets = true

        targetLoadTask = Task { [weak self] in
            guard let self else { return }
            let items: [TargetItem]
            if let step {
                items = await self.registry.targets(for: action, step: step, query: query)
            } else {
                items = await self.registry.targets(for: action, query: query)
            }
            guard !Task.isCancelled, self.targetQueryGeneration == generation else { return }
            self.targetMatches = self.rankTargets(items, actionID: action.id, query: query)
            self.isLoadingTargets = false
            self.selectedIndex = 0
        }
    }

    // MARK: - Plugin Helpers

    private func resetPluginUIState() {
        breadcrumbStack = []
        activePluginDetail = nil
        activePluginForm = nil
        closeSecondaryActions()
    }

    private func closeSecondaryActions() {
        isSecondaryActionsOpen = false
        secondaryActions = []
        secondaryActionIndex = 0
    }

    private func openPluginForm(_ form: PluginFormSpec, target: TargetItem?) {
        selectedTarget = target
        activePluginForm = form
        activePluginDetail = nil
        lastFeedback = nil
        closeSecondaryActions()
    }

    private func makeBreadcrumbStep(from payload: PluginItemPayload, target: TargetItem) -> PluginBreadcrumbStep? {
        guard let stepID = payload.pushesStepID, !stepID.isEmpty else { return nil }
        return PluginBreadcrumbStep(
            pluginID: payload.pluginID,
            actionID: selectedAction?.id ?? payload.pluginID,
            stepID: stepID,
            title: payload.pushTitle ?? target.title,
            placeholder: payload.pushPlaceholder ?? "Search...",
            icon: target.icon
        )
    }

    private func makeDetailFallbackTarget(action: FlitAction) -> TargetItem? {
        guard let detail = activePluginDetail else { return nil }
        let pluginID = currentBreadcrumbStep?.pluginID ?? action.providerID
        let stepID = currentBreadcrumbStep?.stepID ?? ""
        return TargetItem(
            id: "\(action.id):detail",
            title: detail.title,
            subtitle: detail.subtitle,
            icon: detail.icon ?? action.icon,
            payload: .pluginItem(PluginItemPayload(pluginID: pluginID, stepID: stepID, itemID: ""))
        )
    }

    private func applyExecutionFeedback(_ feedback: ExecutionFeedback, target: TargetItem?) -> ExecutionFeedback {
        if let pluginID = feedback.requiresPluginSetupID {
            lastFeedback = feedback
            onRequestPluginSetup?(pluginID)
            return feedback
        }
        if let report = feedback.weatherReport {
            lastFeedback = nil
            activeWeatherReport = report
            selectedTarget = target
            state = .readyToRun
            return feedback
        }
        if let step = feedback.pluginPushStep {
            pushBreadcrumbStep(step)
            if !feedback.message.isEmpty {
                lastFeedback = feedback
            }
            return feedback
        }
        if let form = feedback.pluginForm {
            openPluginForm(form, target: target)
            if !feedback.message.isEmpty {
                lastFeedback = feedback
            }
            return feedback
        }
        if let detail = feedback.pluginDetail {
            activePluginDetail = detail
            activePluginForm = nil
            selectedTarget = target
            closeSecondaryActions()
            if !feedback.message.isEmpty {
                lastFeedback = feedback
            }
            return feedback
        }
        lastFeedback = feedback
        if feedback.shouldDismiss {
            onDismiss?()
        }
        return feedback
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
