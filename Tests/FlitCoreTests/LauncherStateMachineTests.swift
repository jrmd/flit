import Foundation
import Testing
@testable import FlitCore

// MARK: - Test Doubles

private final class RecordingProvider: ActionProvider, @unchecked Sendable {
    let id = "recording-provider"
    private let lock = NSLock()
    private var _executed: [(actionID: String, targetID: String?)] = []

    var executed: [(actionID: String, targetID: String?)] {
        lock.withLock { _executed }
    }

    static let openAction = FlitAction(
        id: "open",
        title: "Open",
        aliases: ["launch", "app"],
        kind: .launchApp,
        icon: .sfSymbol(name: "app"),
        requiresTarget: true,
        placeholder: "App or file...",
        basePriority: 10
    )

    static let emojiAction = FlitAction(
        id: "emoji",
        title: "Emoji",
        aliases: ["em"],
        kind: .emoji,
        icon: .sfSymbol(name: "face.smiling"),
        requiresTarget: true,
        supportsRichPrototype: .emoji,
        placeholder: "Search emojis...",
        basePriority: 5
    )

    static let clipboardAction = FlitAction(
        id: "clipboard",
        title: "Clipboard",
        aliases: ["clip", "cb"],
        kind: .clipboard,
        icon: .sfSymbol(name: "doc.on.clipboard"),
        requiresTarget: true,
        supportsRichPrototype: .clipboard,
        placeholder: "Search clipboard...",
        basePriority: 4
    )

    static let lockAction = FlitAction(
        id: "lock",
        title: "Lock Screen",
        aliases: ["lock"],
        kind: .systemCommand,
        icon: .sfSymbol(name: "lock"),
        requiresTarget: false,
        basePriority: 1
    )

    func actions() -> [FlitAction] {
        [Self.openAction, Self.emojiAction, Self.clipboardAction, Self.lockAction]
    }

    func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        let base: [TargetItem]
        switch action.id {
        case "open":
            base = [
                TargetItem(id: "app-safari", title: "Safari", kindHint: "App", icon: .sfSymbol(name: "safari"), payload: .appURL(URL(fileURLWithPath: "/Applications/Safari.app"))),
                TargetItem(id: "app-finder", title: "Finder", kindHint: "App", icon: .sfSymbol(name: "folder"), payload: .appURL(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))),
                TargetItem(id: "app-notes", title: "Notes", kindHint: "App", icon: .sfSymbol(name: "note.text"), payload: .appURL(URL(fileURLWithPath: "/Applications/Notes.app"))),
                TargetItem(id: "app-mail", title: "Mail", kindHint: "App", icon: .sfSymbol(name: "envelope"), payload: .appURL(URL(fileURLWithPath: "/Applications/Mail.app"))),
                TargetItem(id: "app-terminal", title: "Terminal", kindHint: "App", icon: .sfSymbol(name: "terminal"), payload: .appURL(URL(fileURLWithPath: "/Applications/Utilities/Terminal.app"))),
            ]
        case "emoji":
            base = [
                TargetItem(id: "em-rocket", title: "Rocket", kindHint: "Travel", icon: .emoji("🚀"), payload: .emoji(EmojiPayload(character: "🚀", name: "Rocket", keywords: ["ship"], category: .travel, shortcode: ":rocket:"))),
                TargetItem(id: "em-fire", title: "Fire", kindHint: "Symbols", icon: .emoji("🔥"), payload: .emoji(EmojiPayload(character: "🔥", name: "Fire", keywords: ["hot"], category: .symbols, shortcode: ":fire:"))),
                TargetItem(id: "em-smile", title: "Grinning Face", kindHint: "Smileys", icon: .emoji("😀"), payload: .emoji(EmojiPayload(character: "😀", name: "Grinning Face", keywords: ["happy"], category: .smileys, shortcode: ":grinning:"))),
                TargetItem(id: "em-heart", title: "Red Heart", kindHint: "Symbols", icon: .emoji("❤️"), payload: .emoji(EmojiPayload(character: "❤️", name: "Red Heart", keywords: ["love"], category: .symbols, shortcode: ":heart:"))),
                TargetItem(id: "em-sparkles", title: "Sparkles", kindHint: "Symbols", icon: .emoji("✨"), payload: .emoji(EmojiPayload(character: "✨", name: "Sparkles", keywords: ["shine"], category: .symbols, shortcode: ":sparkles:"))),
            ]
        case "clipboard":
            base = [
                TargetItem(id: "clip-1", title: "Hello world", kindHint: "Text", icon: .sfSymbol(name: "doc.text"), payload: .clipboardItem(ClipboardItemPayload(id: "clip-1", kind: .text, text: "Hello world", previewTitle: "Hello world"))),
            ]
        default:
            base = []
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base.compactMap { item in
            guard let m = FuzzyMatcher.match(query: trimmed, in: item.title) else { return nil }
            var copy = item
            copy.matchScore = m.score
            copy.matchedRanges = m.matchedRanges
            return copy
        }.sorted { $0.matchScore > $1.matchScore }
    }

    func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        lock.withLock { _executed.append((action.id, target?.id)) }
        return .success("Executed \(action.title)")
    }
}

private func makeTempFrecencyStore() -> (FrecencyStore, URL) {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("flit-tests-\(UUID().uuidString)", isDirectory: true)
    let fileURL = dir.appendingPathComponent("frecency.json")
    return (FrecencyStore(fileURL: fileURL, autoSave: false), dir)
}

@Suite("LauncherStateMachine", .serialized)
struct LauncherStateMachineTests {
    @Test("Starts in idleAction and reveals actionMatches after debounce delay")
    @MainActor
    func debounceRevealsActionMatches() async throws {
        let provider = RecordingProvider()
        let registry = ActionRegistry(providers: [provider])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vm = LauncherViewModel(
            registry: registry,
            frecency: frecency,
            actionMatchDelayNanoseconds: 40_000_000
        )

        #expect(vm.state == .idleAction)
        #expect(vm.isDropdownVisible == false)
        #expect(vm.isDualPill == false)

        vm.actionQuery = "op"
        // Immediately after typing, top match updates synchronously while dropdown stays hidden.
        #expect(vm.state == .idleAction)
        #expect(vm.isDropdownVisible == false)
        #expect(vm.visibleActionMatches.first?.action.id == "open")

        try await Task.sleep(nanoseconds: 100_000_000)

        #expect(vm.state == .actionMatches)
        #expect(vm.isDropdownVisible == true)
        #expect(vm.visibleActionMatches.first?.action.id == "open")
        #expect(vm.visibleActionMatches.count <= 4)
    }

    @Test("moveSelectionDown from idleAction instantly opens actionMatches")
    @MainActor
    func downArrowInstantReveal() {
        let provider = RecordingProvider()
        let registry = ActionRegistry(providers: [provider])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vm = LauncherViewModel(
            registry: registry,
            frecency: frecency,
            actionMatchDelayNanoseconds: 10_000_000_000
        )

        vm.actionQuery = "e"
        #expect(vm.state == .idleAction)

        vm.moveSelectionDown()
        #expect(vm.state == .actionMatches)
        #expect(vm.selectedIndex == 0)
        #expect(!vm.visibleActionMatches.isEmpty)
    }

    @Test("Full 4-state cycle: Tab locks action -> targetFilter -> Tab locks target -> readyToRun -> Return executes")
    @MainActor
    func fullFourStateCycle() async {
        let provider = RecordingProvider()
        let registry = ActionRegistry(providers: [provider])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var dismissCount = 0
        let vm = LauncherViewModel(registry: registry, frecency: frecency)
        vm.onDismiss = { dismissCount += 1 }

        vm.actionQuery = "open"
        vm.moveSelectionDown()
        #expect(vm.state == .actionMatches)

        vm.handleTab()
        #expect(vm.state == .targetFilter)
        #expect(vm.isDualPill == true)
        #expect(vm.isDropdownVisible == true)
        #expect(vm.selectedAction?.id == "open")

        await vm.reloadTargetsNow()
        #expect(vm.visibleTargetMatches.count == 5) // Scrollable target list (no 4-item cap)

        vm.moveSelectionDown()
        #expect(vm.selectedIndex == 1)
        let target = vm.highlightedTarget
        #expect(target?.id == "app-finder")

        vm.handleTab()
        #expect(vm.state == .readyToRun)
        #expect(vm.isDualPill == true)
        #expect(vm.isDropdownVisible == false)
        #expect(vm.isReadyBadgeHighlighted == true)
        #expect(vm.selectedTarget?.id == "app-finder")

        let feedback = await vm.handleReturn()
        #expect(feedback?.kind == .success)
        #expect(provider.executed.count == 1)
        #expect(provider.executed[0].actionID == "open")
        #expect(provider.executed[0].targetID == "app-finder")
        #expect(dismissCount == 1)
    }

    @Test("Backspace on empty target unlocks back to idleAction; non-empty target does not unlock")
    @MainActor
    func backspaceUnlocksEmptyTarget() async {
        let provider = RecordingProvider()
        let registry = ActionRegistry(providers: [provider])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vm = LauncherViewModel(registry: registry, frecency: frecency)
        vm.lockAction(RecordingProvider.openAction)
        #expect(vm.state == .targetFilter)

        vm.targetQuery = "saf"
        vm.handleBackspaceOnEmptyTarget()
        #expect(vm.state == .targetFilter)
        #expect(vm.selectedAction?.id == "open")

        vm.targetQuery = ""
        vm.handleBackspaceOnEmptyTarget()
        #expect(vm.state == .idleAction)
        #expect(vm.isDualPill == false)
        #expect(vm.selectedAction == nil)
        #expect(vm.actionQuery == "Open")
    }

    @Test("focusRequestID increments on show, lockAction, readyToRun step-back, and unlock")
    @MainActor
    func focusRequestIDAndReadyToRunBackspace() {
        let provider = RecordingProvider()
        let registry = ActionRegistry(providers: [provider])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vm = LauncherViewModel(registry: registry, frecency: frecency)
        let id0 = vm.focusRequestID

        vm.prepareToShow(previousApp: nil)
        let id1 = vm.focusRequestID
        #expect(id1 > id0)

        vm.lockAction(RecordingProvider.openAction)
        let id2 = vm.focusRequestID
        #expect(id2 > id1)

        vm.lockTarget(TargetItem(
            id: "app-safari",
            title: "Safari",
            icon: .sfSymbol(name: "safari"),
            payload: .appURL(URL(fileURLWithPath: "/Applications/Safari.app"))
        ))
        #expect(vm.state == .readyToRun)

        // Backspace in readyToRun for target-requiring action steps back to targetFilter & bumps focusRequestID.
        vm.handleBackspaceOnEmptyTarget()
        let id3 = vm.focusRequestID
        #expect(vm.state == .targetFilter)
        #expect(vm.selectedAction?.id == "open")
        #expect(vm.targetQuery == "Safari")
        #expect(id3 > id2)

        // Clearing targetQuery and pressing Backspace unlocks back to idleAction & bumps focusRequestID.
        vm.targetQuery = ""
        vm.handleBackspaceOnEmptyTarget()
        let id4 = vm.focusRequestID
        #expect(vm.state == .idleAction)
        #expect(vm.selectedAction == nil)
        #expect(id4 > id3)

        // Standalone action in readyToRun unlocks straight back to idleAction.
        vm.lockAction(RecordingProvider.lockAction)
        #expect(vm.state == .readyToRun)
        let id5 = vm.focusRequestID
        vm.handleBackspaceOnEmptyTarget()
        #expect(vm.state == .idleAction)
        #expect(vm.focusRequestID > id5)
    }

    @Test("Standalone Settings-style action executes cleanly from omnibox query")
    @MainActor
    func standaloneSettingsAction() async throws {
        final class MockSettingsProvider: ActionProvider, @unchecked Sendable {
            let id = "flit-settings"
            var opened = 0
            func actions() -> [FlitAction] {
                [FlitAction(
                    id: "flit-settings",
                    title: "Settings",
                    aliases: ["preferences", "prefs", "hotkey"],
                    kind: .custom,
                    icon: .sfSymbol(name: "gearshape.fill"),
                    requiresTarget: false,
                    basePriority: 70
                )]
            }
            func targets(for action: FlitAction, query: String) async -> [TargetItem] { [] }
            func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
                opened += 1
                return .success("Opened Settings", shouldDismiss: true)
            }
        }

        let settingsProvider = MockSettingsProvider()
        let registry = ActionRegistry(providers: [settingsProvider])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vm = LauncherViewModel(registry: registry, frecency: frecency)
        vm.actionQuery = "settings"
        let feedback = await vm.handleReturn()
        #expect(feedback?.kind == .success)
        #expect(settingsProvider.opened == 1)
    }

    @Test("Escape peels back dropdown -> target -> dismiss in exact order")
    @MainActor
    func escapePeelsBack() {
        let provider = RecordingProvider()
        let registry = ActionRegistry(providers: [provider])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var dismissed = 0
        let vm = LauncherViewModel(registry: registry, frecency: frecency)
        vm.onDismiss = { dismissed += 1 }

        // From actionMatches -> idleAction -> dismiss
        vm.actionQuery = "op"
        vm.moveSelectionDown()
        #expect(vm.state == .actionMatches)

        vm.handleEscape()
        #expect(vm.state == .idleAction)
        #expect(dismissed == 0)

        vm.handleEscape()
        #expect(dismissed == 1)

        // From readyToRun -> idleAction -> dismiss
        vm.lockAction(RecordingProvider.openAction)
        vm.lockTarget(TargetItem(id: "app-safari", title: "Safari", icon: .sfSymbol(name: "safari"), payload: .appURL(URL(fileURLWithPath: "/Applications/Safari.app"))))
        #expect(vm.state == .readyToRun)

        vm.handleEscape()
        #expect(vm.state == .idleAction)
        #expect(vm.selectedAction == nil)
        #expect(vm.selectedTarget == nil)
        #expect(dismissed == 1)

        vm.handleEscape()
        #expect(dismissed == 2)
    }

    @Test("Command+G togglePresentationMode flips .compact <-> .rich and updates visible target cap")
    @MainActor
    func togglePresentationMode() async {
        let provider = RecordingProvider()
        let registry = ActionRegistry(providers: [provider])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vm = LauncherViewModel(registry: registry, frecency: frecency, defaultPresentationMode: .compact)
        vm.lockAction(RecordingProvider.emojiAction)
        await vm.reloadTargetsNow()

        #expect(vm.activePrototypeKind == .emoji)
        #expect(vm.effectivePresentationMode == .compact)
        #expect(vm.visibleTargetMatches.count == 5) // Scrollable compact dropdown

        vm.togglePresentationMode()
        #expect(vm.presentationMode == .rich)
        #expect(vm.effectivePresentationMode == .rich)
        #expect(vm.visibleTargetMatches.count == 5)

        // Category filter applies inside emoji targetFilter.
        vm.setEmojiCategory(.symbols)
        #expect(vm.filteredTargetMatches.count == 3)
        #expect(vm.selectedIndex == 0)

        vm.togglePresentationMode()
        #expect(vm.presentationMode == .compact)
        #expect(vm.effectivePresentationMode == .compact)
        #expect(vm.visibleTargetMatches.count == 3)
    }

    @Test("Standalone action skips targetFilter and enters readyToRun, executing cleanly on Return")
    @MainActor
    func standaloneAction() async {
        let provider = RecordingProvider()
        let registry = ActionRegistry(providers: [provider])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var dismissed = 0
        let vm = LauncherViewModel(registry: registry, frecency: frecency)
        vm.onDismiss = { dismissed += 1 }

        vm.actionQuery = "lock"
        vm.handleTab()
        #expect(vm.state == .readyToRun)
        #expect(vm.isReadyBadgeHighlighted == true)
        #expect(vm.selectedAction?.id == "lock")
        #expect(vm.selectedTarget == nil)

        let feedback = await vm.handleReturn()
        #expect(feedback?.kind == .success)
        #expect(provider.executed.count == 1)
        #expect(provider.executed[0].actionID == "lock")
        #expect(provider.executed[0].targetID == nil)
        #expect(dismissed == 1)
    }

    @Test("PasteController returns .copiedFallback when accessibilityChecker returns false")
    @MainActor
    func pasteControllerAccessibilityFallback() async {
        var didHide = false
        var pasteCalled = false

        let controller = PasteController(
            pasteDelayNanoseconds: 0,
            accessibilityChecker: { false },
            synthesizePasteOverride: {
                pasteCalled = true
                return true
            }
        )

        #expect(controller.isAccessibilityTrusted() == false)
        let feedback = await controller.pasteText(
            "Flit test payload",
            label: "Flit test",
            restoreApp: nil,
            onBeforePaste: { didHide = true }
        )

        #expect(didHide == true)
        #expect(pasteCalled == false)
        #expect(feedback.kind == .copiedFallback)
        #expect(feedback.didCopyFallback == true)
        #expect(feedback.shouldDismiss == true)
    }

    @Test("PasteController calls synthesizePasteOverride and returns .success when trusted")
    @MainActor
    func pasteControllerTrustedSuccess() async {
        var didHide = false
        var pasteCalled = false

        let controller = PasteController(
            pasteDelayNanoseconds: 0,
            accessibilityChecker: { true },
            synthesizePasteOverride: {
                pasteCalled = true
                return true
            }
        )

        #expect(controller.isAccessibilityTrusted() == true)
        let feedback = await controller.pasteText(
            "🚀",
            label: "🚀",
            restoreApp: nil,
            onBeforePaste: { didHide = true }
        )

        #expect(didHide == true)
        #expect(pasteCalled == true)
        #expect(feedback.kind == .success)
        #expect(feedback.didCopyFallback == false)
    }

    @Test("ActionExecutor auto-pastes emoji target with PasteController fallback")
    @MainActor
    func actionExecutorAutoPastesEmojiWithFallback() async throws {
        let provider = RecordingProvider()
        let registry = ActionRegistry(providers: [provider])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let controller = PasteController(
            pasteDelayNanoseconds: 0,
            accessibilityChecker: { false }
        )
        let executor = ActionExecutor(
            registry: registry,
            frecency: frecency,
            pasteController: controller,
            autoPasteRichTargets: true
        )

        var hid = false
        let target = TargetItem(
            id: "em-rocket",
            title: "Rocket",
            icon: .emoji("🚀"),
            payload: .emoji(EmojiPayload(character: "🚀", name: "Rocket", category: .travel))
        )
        let feedback = try await executor.execute(
            action: RecordingProvider.emojiAction,
            target: target,
            previousFrontmostApp: nil,
            onRequestHideForPaste: { hid = true }
        )

        #expect(hid == true)
        #expect(feedback.kind == .copiedFallback)
        #expect(feedback.didCopyFallback == true)
        let score = await frecency.score(for: FrecencyStore.targetKey(actionID: "emoji", targetID: "em-rocket"), at: .now)
        #expect(score > 0)
    }

    @Test("pauseForHide cancels pending action debounce and resumeOnShow preserves targetFilter state")
    @MainActor
    func pauseForHideAndResumeOnShow() async throws {
        let provider = RecordingProvider()
        let registry = ActionRegistry(providers: [provider])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vm = LauncherViewModel(
            registry: registry,
            frecency: frecency,
            actionMatchDelayNanoseconds: 40_000_000
        )

        // Pending debounce timer should be cancelled by pauseForHide so state stays .idleAction.
        vm.actionQuery = "op"
        #expect(vm.state == .idleAction)
        vm.pauseForHide()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(vm.state == .idleAction)

        // Preserved targetFilter state survives pauseForHide + resumeOnShow intact.
        vm.lockAction(RecordingProvider.openAction)
        await vm.reloadTargetsNow()
        vm.targetQuery = "a"
        await vm.reloadTargetsNow()
        vm.moveSelectionDown()
        let preservedIndex = vm.selectedIndex
        let focusBefore = vm.focusRequestID

        vm.pauseForHide()
        vm.resumeOnShow(previousApp: nil)

        #expect(vm.state == .targetFilter)
        #expect(vm.actionQuery == "Open")
        #expect(vm.targetQuery == "a")
        #expect(vm.selectedAction?.id == "open")
        #expect(vm.selectedIndex == preservedIndex)
        #expect(vm.focusRequestID > focusBefore)
    }

    @Test("prepareToShowAction locks Clipboard or Emoji directly; Escape dismisses and Backspace unlocks")
    @MainActor
    func prepareToShowActionDirectShortcuts() async {
        final class ClipAndEmojiProvider: ActionProvider, @unchecked Sendable {
            let id = "ClipAndEmojiProvider"
            static let clipAction = FlitAction(
                id: "clipboard",
                title: "Clipboard",
                kind: .clipboard,
                icon: .sfSymbol(name: "doc.on.clipboard"),
                requiresTarget: true,
                supportsRichPrototype: .clipboard,
                placeholder: "Search clipboard..."
            )
            static let emojiAction = FlitAction(
                id: "emoji",
                title: "Emoji",
                kind: .emoji,
                icon: .sfSymbol(name: "face.smiling"),
                requiresTarget: true,
                supportsRichPrototype: .emoji,
                placeholder: "Search emojis..."
            )
            func actions() -> [FlitAction] { [Self.clipAction, Self.emojiAction] }
            func targets(for action: FlitAction, query: String) async -> [TargetItem] {
                if action.id == "clipboard" {
                    return [TargetItem(id: "c1", title: "Copied", icon: .sfSymbol(name: "doc.text"), payload: .text("Copied"))]
                }
                return [TargetItem(id: "e1", title: "Rocket", icon: .emoji("🚀"), payload: .emoji(EmojiPayload(character: "🚀", name: "Rocket", category: .travel)))]
            }
            func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
                .success("OK")
            }
        }

        let registry = ActionRegistry(providers: [ClipAndEmojiProvider()])
        let (frecency, tempDir) = makeTempFrecencyStore()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var dismissed = 0
        let vm = LauncherViewModel(registry: registry, frecency: frecency, defaultPresentationMode: .rich)
        vm.onDismiss = { dismissed += 1 }

        // Direct open to Clipboard lands straight in targetFilter with rich mode & targets.
        vm.prepareToShowAction(id: "clipboard", previousApp: nil)
        await vm.reloadTargetsNow()
        #expect(vm.state == .targetFilter)
        #expect(vm.selectedAction?.id == "clipboard")
        #expect(vm.presentationMode == .rich)
        #expect(vm.targetMatches.first?.title == "Copied")

        // Single Escape dismisses a shortcut-summoned picker immediately.
        vm.handleEscape()
        #expect(dismissed == 1)

        // Direct open to Emoji also lands straight in targetFilter; Backspace unlocks back to idleAction.
        vm.prepareToShowAction(id: "emoji", previousApp: nil)
        await vm.reloadTargetsNow()
        #expect(vm.state == .targetFilter)
        #expect(vm.selectedAction?.id == "emoji")
        #expect(vm.targetMatches.first?.title == "Rocket")

        vm.handleBackspaceOnEmptyTarget()
        #expect(vm.state == .idleAction)
        #expect(vm.selectedAction == nil)
        #expect(dismissed == 1)
    }
}
