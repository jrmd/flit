import AppKit
import SwiftUI

/// Floating non-activating spotlight-style panel matching the Flit Elyx capsule aesthetic.
/// Captures `NSWorkspace.shared.frontmostApplication` right before appearing so actions
/// like Paste / Finder context always target the previously active app.
@MainActor
public final class LauncherPanel: NSPanel {
    public private(set) var previousFrontmostApp: NSRunningApplication?
    public var onDismissRequested: (() -> Void)?
    public var onCancelRequested: (() -> Void)?
    public var onKeyDown: ((NSEvent) -> Bool)?

    nonisolated(unsafe) private var globalClickMonitor: Any?
    nonisolated(unsafe) private var localKeyMonitor: Any?

    /// Anchor Y (from screen top, fraction of visibleFrame height) matching Elyx 280/900.
    private let verticalAnchorFraction: CGFloat = 0.28

    /// Fixed window width covering the widest capsule / rich popover plus shadow margins
    /// so horizontal `midX` never jumps and shadows never clip during `340 ↔ 500 ↔ 560` morphs.
    private static let fixedContentWidth: CGFloat = max(
        FlitMetrics.dualCapsuleWidth,
        FlitMetrics.panelMaxRichWidth
    )
    private static let fixedPanelWidth: CGFloat = fixedContentWidth + FlitMetrics.panelShadowMarginHorizontal * 2

    /// Current logical content bounds inside the panel (excluding shadow margins).
    private var contentAreaSize: CGSize = CGSize(
        width: FlitMetrics.actionCapsuleWidth,
        height: FlitMetrics.capsuleHeight
    )

    public init() {
        let initialSize = Self.panelSize(forContentHeight: FlitMetrics.capsuleHeight)
        super.init(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .ignoresCycle,
            .transient
        ]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        animationBehavior = .none
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        acceptsMouseMovedEvents = true
        becomesKeyOnlyIfNeeded = false
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public override func cancelOperation(_ sender: Any?) {
        if let onCancelRequested {
            onCancelRequested()
        } else {
            onDismissRequested?()
        }
    }

    public func setRootView<Content: View>(_ view: Content) {
        let hostingView = FirstMouseHostingView(rootView: view)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.sizingOptions = []
        hostingView.contentAreaSizeProvider = { [weak self] in
            self?.contentAreaSize ?? CGSize(
                width: FlitMetrics.actionCapsuleWidth,
                height: FlitMetrics.capsuleHeight
            )
        }
        hostingView.onOutsideContentClick = { [weak self] in
            self?.onDismissRequested?()
        }
        contentView = hostingView
    }

    /// Shows the panel centered on the screen containing the mouse pointer, capturing
    /// the currently active application before Flit takes key focus.
    public func showCapturingFrontmostApp(
        preferredFocusIdentifier: NSUserInterfaceItemIdentifier? = FlitTextField.actionFieldIdentifier,
        onWillShow: ((NSRunningApplication?) -> Void)? = nil
    ) {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let frontmost, frontmost.processIdentifier != ownPID {
            previousFrontmostApp = frontmost
        }

        onWillShow?(previousFrontmostApp)

        positionOnActiveScreen(contentSize: contentAreaSize)
        installEventMonitors()

        alphaValue = 1.0
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
        if let id = preferredFocusIdentifier {
            focusActiveTextField(preferring: id)

            // Ensure first responder sticks after SwiftUI layout commits on repeated toggles.
            Task { @MainActor [weak self] in
                guard let self, self.isVisible else { return }
                self.focusActiveTextField(preferring: id)
            }
        }
    }

    /// Finds the active editable `NSTextField` inside the panel (preferring `identifier` when provided),
    /// makes it first responder, and places the caret at the end of its current text.
    public func focusActiveTextField(preferring identifier: NSUserInterfaceItemIdentifier? = nil) {
        guard isVisible, let root = contentView else { return }
        let preferred = identifier.flatMap { Self.findEditableTextField(in: root, matching: $0) }
        guard let field = preferred ?? Self.findEditableTextField(in: root, matching: nil) else { return }

        if field.currentEditor() == nil || (firstResponder as? NSTextView)?.delegate !== field {
            makeFirstResponder(field)
        }
        if let editor = field.currentEditor() {
            let length = (field.stringValue as NSString).length
            editor.selectedRange = NSRange(location: length, length: 0)
        }
    }

    private static func findEditableTextField(
        in view: NSView,
        matching identifier: NSUserInterfaceItemIdentifier?
    ) -> NSTextField? {
        if let field = view as? NSTextField,
           field.isEditable,
           !field.isHidden,
           field.alphaValue > 0.01,
           (identifier == nil || field.identifier == identifier) {
            return field
        }
        for subview in view.subviews {
            if let match = findEditableTextField(in: subview, matching: identifier) {
                return match
            }
        }
        return nil
    }

    public func hidePanel() {
        removeEventMonitors()
        orderOut(nil)
    }

    public func resetContentSizeToIdle() {
        contentAreaSize = CGSize(
            width: FlitMetrics.actionCapsuleWidth,
            height: FlitMetrics.capsuleHeight
        )
    }

    public func updateContentSize(_ newSize: CGSize, animated: Bool = false) {
        let clamped = CGSize(
            width: max(FlitMetrics.actionCapsuleWidth, newSize.width),
            height: max(FlitMetrics.capsuleHeight, newSize.height)
        )
        contentAreaSize = clamped
        guard isVisible else { return }

        // Keep panel width & origin.x fixed so SwiftUI width morphs stay perfectly centered
        // without AppKit/SwiftUI window-resize lag or shadow clipping.
        let targetFrame = computeFrame(forContentHeight: clamped.height, preservingTopEdgeFrom: frame)
        guard abs(targetFrame.height - frame.height) > 0.5
            || abs(targetFrame.origin.y - frame.origin.y) > 0.5
        else {
            return
        }

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(targetFrame, display: true)
            }
        } else {
            setFrame(targetFrame, display: true)
        }
    }

    public func updateAppearance(override colorScheme: ColorScheme?) {
        if let colorScheme {
            appearance = NSAppearance(named: colorScheme == .light ? .aqua : .darkAqua)
        } else {
            appearance = nil
        }
    }

    private func positionOnActiveScreen(contentSize: CGSize) {
        let screen = activeScreen()
        let visible = screen.visibleFrame
        let size = Self.panelSize(forContentHeight: contentSize.height)
        let originX = visible.midX - size.width / 2.0
        let capsuleTopY = visible.maxY - visible.height * verticalAnchorFraction
        let originY = capsuleTopY + FlitMetrics.panelShadowMarginTop - size.height
        let frameRect = NSRect(x: originX.rounded(), y: originY.rounded(), width: size.width, height: size.height)
        setFrame(frameRect, display: true)
    }

    private func computeFrame(forContentHeight contentHeight: CGFloat, preservingTopEdgeFrom current: NSRect) -> NSRect {
        let size = Self.panelSize(forContentHeight: contentHeight)
        let originY = current.maxY - size.height
        return NSRect(x: current.origin.x, y: originY.rounded(), width: size.width, height: size.height)
    }

    private func activeScreen() -> NSScreen {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }

    private static func panelSize(forContentHeight contentHeight: CGFloat) -> CGSize {
        CGSize(
            width: fixedPanelWidth,
            height: contentHeight + FlitMetrics.panelShadowMarginTop + FlitMetrics.panelShadowMarginBottom
        )
    }

    private func installEventMonitors() {
        removeEventMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onDismissRequested?()
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self else { return event }
            if self.onKeyDown?(event) == true {
                return nil
            }
            return event
        }
    }

    private func removeEventMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }

    deinit {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

/// Hosting view subclass that accepts first-mouse clicks even when the panel is non-activating,
/// and dismisses Flit when clicking in the transparent margin beside a narrower capsule.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    var contentAreaSizeProvider: (() -> CGSize)?
    var onOutsideContentClick: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if isPointOutsideContentArea(event.locationInWindow) {
            onOutsideContentClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if isPointOutsideContentArea(event.locationInWindow) {
            onOutsideContentClick?()
            return
        }
        super.rightMouseDown(with: event)
    }

    private func isPointOutsideContentArea(_ windowPoint: NSPoint) -> Bool {
        guard let contentSize = contentAreaSizeProvider?() else { return false }
        let localPoint = convert(windowPoint, from: nil)
        let contentX = (bounds.width - contentSize.width) * 0.5
        let contentY = isFlipped
            ? FlitMetrics.panelShadowMarginTop
            : bounds.maxY - FlitMetrics.panelShadowMarginTop - contentSize.height
        let contentRect = NSRect(
            x: contentX,
            y: contentY,
            width: contentSize.width,
            height: contentSize.height
        )
        return !contentRect.contains(localPoint)
    }
}
