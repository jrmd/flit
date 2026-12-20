@preconcurrency import AppKit
import Foundation

/// Coordinates action execution across `ActionRegistry`, `FrecencyStore`, and `PasteController`.
public final class ActionExecutor: Sendable {
    public let registry: ActionRegistry
    public let frecency: FrecencyStore
    public let pasteController: any PasteControlling

    /// When `true`, executing an `.emoji` or `.clipboardItem` target automatically invokes
    /// `pasteController` to hide the panel, restore `previousFrontmostApp`, and Cmd+V paste
    /// (falling back to clipboard copy if Accessibility permission is not granted).
    public let autoPasteRichTargets: Bool

    public init(
        registry: ActionRegistry,
        frecency: FrecencyStore = FrecencyStore(),
        pasteController: any PasteControlling = PasteController(),
        autoPasteRichTargets: Bool = true
    ) {
        self.registry = registry
        self.frecency = frecency
        self.pasteController = pasteController
        self.autoPasteRichTargets = autoPasteRichTargets
    }

    /// Executes `action` with optional `target`, records frecency on non-error outcomes,
    /// and handles auto-paste / clipboard fallback for `.emoji` and `.clipboardItem` payloads.
    public func execute(
        action: FlitAction,
        target: TargetItem?,
        previousFrontmostApp: NSRunningApplication? = nil,
        onRequestHideForPaste: (@MainActor () -> Void)? = nil
    ) async throws -> ExecutionFeedback {
        let providerFeedback = try await registry.execute(action: action, target: target)

        let finalFeedback: ExecutionFeedback
        if autoPasteRichTargets,
           providerFeedback.kind != .error,
           let target,
           let pastedFeedback = await pasteRichTargetIfApplicable(
               target,
               restoreApp: previousFrontmostApp,
               onBeforePaste: { onRequestHideForPaste?() }
           ) {
            finalFeedback = pastedFeedback
        } else {
            finalFeedback = providerFeedback
        }

        if finalFeedback.kind != .error {
            await frecency.record(key: FrecencyStore.actionKey(action.id), at: .now)
            if let target {
                await frecency.record(key: FrecencyStore.targetKey(actionID: action.id, targetID: target.id), at: .now)
            }
        }

        return finalFeedback
    }

    /// Convenience helper for directly pasting an `.emoji` or `.clipboardItem` target.
    @MainActor
    public func pasteRichTargetIfApplicable(
        _ target: TargetItem,
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback? {
        switch target.payload {
        case .emoji(let emoji):
            return await pasteController.pasteText(
                emoji.character,
                label: emoji.character,
                restoreApp: restoreApp,
                onBeforePaste: onBeforePaste
            )
        case .clipboardItem(let item):
            return await pasteController.pasteClipboardItem(
                item,
                restoreApp: restoreApp,
                onBeforePaste: onBeforePaste
            )
        default:
            return nil
        }
    }
}
