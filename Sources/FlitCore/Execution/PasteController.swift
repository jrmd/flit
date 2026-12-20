@preconcurrency import AppKit
import ApplicationServices
import Foundation

/// Abstracts clipboard-writing and simulated Cmd+V pasting so tests can substitute a mock.
public protocol PasteControlling: Sendable {
    func isAccessibilityTrusted() -> Bool

    @MainActor
    func pasteText(
        _ text: String,
        label: String?,
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback

    @MainActor
    func pasteURL(
        _ url: URL,
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback

    @MainActor
    func pasteImage(
        data: Data,
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback

    @MainActor
    func pasteFileURLs(
        _ urls: [URL],
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback

    @MainActor
    func pasteClipboardItem(
        _ item: ClipboardItemPayload,
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback
}

/// Writes text, URLs, images, or file URLs to `NSPasteboard.general`, hides the launcher panel,
/// reactivates the previously frontmost application, and synthesizes Cmd+V via `CGEvent` when
/// Accessibility permission is granted. Otherwise leaves content on the clipboard and returns
/// `.copiedFallback`.
public struct PasteController: PasteControlling, Sendable {
    public let pasteDelayNanoseconds: UInt64
    private let accessibilityChecker: @Sendable () -> Bool
    private let synthesizePasteOverride: (@MainActor () -> Bool)?

    public init(
        pasteDelayNanoseconds: UInt64 = 65_000_000,
        accessibilityChecker: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        synthesizePasteOverride: (@MainActor () -> Bool)? = nil
    ) {
        self.pasteDelayNanoseconds = pasteDelayNanoseconds
        self.accessibilityChecker = accessibilityChecker
        self.synthesizePasteOverride = synthesizePasteOverride
    }

    public func isAccessibilityTrusted() -> Bool {
        accessibilityChecker()
    }

    @MainActor
    public func pasteText(
        _ text: String,
        label: String? = nil,
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        Self.markSelfWrite(on: pasteboard)

        let display = label ?? shortPreview(for: text)
        return await finishPaste(
            successMessage: "Pasted \(display)",
            fallbackMessage: "Copied \(display) to clipboard",
            restoreApp: restoreApp,
            onBeforePaste: onBeforePaste
        )
    }

    @MainActor
    public func pasteURL(
        _ url: URL,
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        pasteboard.setString(url.absoluteString, forType: .string)
        Self.markSelfWrite(on: pasteboard)

        let display = url.host ?? url.lastPathComponent
        return await finishPaste(
            successMessage: "Pasted \(display)",
            fallbackMessage: "Copied link to clipboard",
            restoreApp: restoreApp,
            onBeforePaste: onBeforePaste
        )
    }

    @MainActor
    public func pasteImage(
        data: Data,
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if let image = NSImage(data: data) {
            pasteboard.writeObjects([image])
        } else {
            pasteboard.setData(data, forType: .png)
        }
        Self.markSelfWrite(on: pasteboard)

        return await finishPaste(
            successMessage: "Pasted image",
            fallbackMessage: "Copied image to clipboard",
            restoreApp: restoreApp,
            onBeforePaste: onBeforePaste
        )
    }

    @MainActor
    public func pasteFileURLs(
        _ urls: [URL],
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        Self.markSelfWrite(on: pasteboard)

        let label = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files"
        return await finishPaste(
            successMessage: "Pasted \(label)",
            fallbackMessage: "Copied \(label) to clipboard",
            restoreApp: restoreApp,
            onBeforePaste: onBeforePaste
        )
    }

    @MainActor
    public func pasteClipboardItem(
        _ item: ClipboardItemPayload,
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback {
        switch item.kind {
        case .text, .color:
            let content = item.text ?? item.previewTitle
            return await pasteText(content, label: item.previewTitle, restoreApp: restoreApp, onBeforePaste: onBeforePaste)
        case .url:
            if let url = item.url {
                return await pasteURL(url, restoreApp: restoreApp, onBeforePaste: onBeforePaste)
            }
            let content = item.text ?? item.previewTitle
            return await pasteText(content, label: item.previewTitle, restoreApp: restoreApp, onBeforePaste: onBeforePaste)
        case .image:
            if let data = item.imageData {
                return await pasteImage(data: data, restoreApp: restoreApp, onBeforePaste: onBeforePaste)
            }
            if let path = item.imagePath, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
                return await pasteImage(data: data, restoreApp: restoreApp, onBeforePaste: onBeforePaste)
            }
            return .error("Image data is no longer available.")
        case .file:
            if let urls = item.fileURLs, !urls.isEmpty {
                return await pasteFileURLs(urls, restoreApp: restoreApp, onBeforePaste: onBeforePaste)
            }
            let content = item.text ?? item.previewTitle
            return await pasteText(content, label: item.previewTitle, restoreApp: restoreApp, onBeforePaste: onBeforePaste)
        }
    }

    /// Prompts macOS Accessibility permission dialog when needed.
    public static func requestAccessibilityPermission() {
        let key = "AXTrustedCheckOptionPrompt"
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // MARK: - Private Helpers

    @MainActor
    private func finishPaste(
        successMessage: String,
        fallbackMessage: String,
        restoreApp: NSRunningApplication?,
        onBeforePaste: @MainActor () -> Void
    ) async -> ExecutionFeedback {
        onBeforePaste()

        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let app = restoreApp, app.processIdentifier != ownPID, !app.isTerminated {
            _ = app.activate()
        }

        guard isAccessibilityTrusted() else {
            return .copiedFallback(
                "\(fallbackMessage) — enable Accessibility for auto-paste",
                shouldDismiss: true
            )
        }

        if pasteDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: pasteDelayNanoseconds)
        }

        let didPost: Bool
        if let override = synthesizePasteOverride {
            didPost = override()
        } else {
            didPost = Self.postCommandV()
        }

        if didPost {
            return .success(successMessage, shouldDismiss: true)
        } else {
            return .copiedFallback(fallbackMessage, shouldDismiss: true)
        }
    }

    /// Marks Flit-originated pasteboard writes so `ClipboardStore` skips re-capturing them.
    @MainActor
    private static func markSelfWrite(on pasteboard: NSPasteboard) {
        pasteboard.addTypes([ClipboardStore.selfWrittenPasteboardType], owner: nil)
        pasteboard.setString("paste", forType: ClipboardStore.selfWrittenPasteboardType)
    }

    /// Posts virtual key `0x09` ('v') with `.maskCommand` to the HID event tap.
    @MainActor
    private static func postCommandV() -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        let vKeyCode: CGKeyCode = 0x09
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    private func shortPreview(for text: String) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.count > 24 else { return singleLine }
        return String(singleLine.prefix(24)) + "…"
    }
}
