import AppKit
import Carbon.HIToolbox
import Foundation

/// Persisted global hotkey shortcut descriptor (`Codable` for `UserDefaults` / JSON persistence).
public struct HotkeyShortcut: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32
    public var displayString: String

    public init(keyCode: UInt32, carbonModifiers: UInt32, displayString: String? = nil) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.displayString = displayString ?? Self.format(keyCode: keyCode, carbonModifiers: carbonModifiers)
    }

    public static let optionSpace = HotkeyShortcut(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(optionKey),
        displayString: "⌥ Space"
    )

    public static let commandSpace = HotkeyShortcut(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(cmdKey),
        displayString: "⌘ Space"
    )

    public static let controlSpace = HotkeyShortcut(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(controlKey),
        displayString: "⌃ Space"
    )

    public static let presets: [HotkeyShortcut] = [
        .optionSpace,
        .commandSpace,
        .controlSpace
    ]

    public var isCommandSpace: Bool {
        keyCode == UInt32(kVK_Space) && carbonModifiers == UInt32(cmdKey)
    }

    /// Converts AppKit `NSEvent.ModifierFlags` to Carbon modifier mask.
    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    public static func format(keyCode: UInt32, carbonModifiers: UInt32) -> String {
        var parts: [String] = []
        if carbonModifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if carbonModifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if carbonModifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        parts.append(keyName(for: keyCode))
        return parts.joined(separator: " ")
    }

    public static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Escape: return "Esc"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Grave: return "`"
        default: return "Key \(keyCode)"
        }
    }

    // MARK: - Persistence

    public static let userDefaultsKey = "flit.hotkeyShortcut"

    public static func load(from defaults: UserDefaults = .standard) -> HotkeyShortcut {
        guard let data = defaults.data(forKey: userDefaultsKey),
              let decoded = try? JSONDecoder().decode(HotkeyShortcut.self, from: data) else {
            return .optionSpace
        }
        return decoded
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.userDefaultsKey)
        }
    }
}

/// Manages a single configurable global hotkey using Carbon `RegisterEventHotKey`.
@MainActor
@Observable
public final class HotkeyManager {
    public static let shared = HotkeyManager()

    private static let hotKeySignature: OSType = 0x464C_4954 // "FLIT"
    private static let hotKeyID: UInt32 = 1

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private var onTrigger: (@MainActor () -> Void)?
    private var isPausedForRecording: Bool = false

    public private(set) var isEnabled: Bool = true
    public private(set) var shortcut: HotkeyShortcut = HotkeyShortcut.load()
    public private(set) var lastRegistrationStatus: OSStatus = noErr
    public private(set) var conflictMessage: String?

    private init() {}

    public func register(
        shortcut: HotkeyShortcut? = nil,
        enabled: Bool = true,
        handler: @escaping @MainActor () -> Void
    ) {
        let resolvedShortcut = shortcut ?? self.shortcut
        self.shortcut = resolvedShortcut
        self.isEnabled = enabled
        self.onTrigger = handler

        installEventHandlerIfNeeded()
        applyRegistration()
    }

    /// Rebinds the global hotkey live without restarting, persisting the new shortcut.
    @discardableResult
    public func updateShortcut(_ newShortcut: HotkeyShortcut, defaults: UserDefaults = .standard) -> OSStatus {
        self.shortcut = newShortcut
        newShortcut.save(to: defaults)
        return applyRegistration()
    }

    public func setEnabled(_ enabled: Bool) {
        self.isEnabled = enabled
        applyRegistration()
    }

    /// Temporarily unregisters the active Carbon hotkey while the user records a new shortcut.
    public func pauseForRecording() {
        isPausedForRecording = true
        unregisterHotKeyOnly()
    }

    /// Resumes registering the active shortcut after recording ends or is canceled.
    public func resumeAfterRecording() {
        isPausedForRecording = false
        applyRegistration()
    }

    public func unregister() {
        unregisterHotKeyOnly()
        if let handlerRef = eventHandlerRef {
            RemoveEventHandler(handlerRef)
            eventHandlerRef = nil
        }
    }

    @discardableResult
    private func applyRegistration() -> OSStatus {
        installEventHandlerIfNeeded()
        unregisterHotKeyOnly()
        conflictMessage = nil

        guard isEnabled, !isPausedForRecording else {
            lastRegistrationStatus = noErr
            return noErr
        }

        let id = EventHotKeyID(signature: Self.hotKeySignature, id: Self.hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.carbonModifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        self.hotKeyRef = ref
        self.lastRegistrationStatus = status

        if status != noErr {
            if shortcut.isCommandSpace {
                conflictMessage = "⌘ Space is already claimed by Spotlight. Disable it in System Settings → Keyboard → Keyboard Shortcuts → Spotlight, then retry."
            } else {
                conflictMessage = "\(shortcut.displayString) could not be registered (error \(status)). Choose another shortcut."
            }
        } else if shortcut.isCommandSpace && ref == nil {
            conflictMessage = "⌘ Space may be claimed by Spotlight. Disable Spotlight's shortcut in System Settings → Keyboard → Keyboard Shortcuts."
        }

        return status
    }

    private func unregisterHotKeyOnly() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr,
                  hotKeyID.signature == HotkeyManager.hotKeySignature,
                  hotKeyID.id == HotkeyManager.hotKeyID else {
                return OSStatus(eventNotHandledErr)
            }

            Task { @MainActor in
                HotkeyManager.shared.handleHotKeyPressed()
            }
            return noErr
        }

        var installedRef: EventHandlerRef?
        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            nil,
            &installedRef
        )
        self.eventHandlerRef = installedRef
    }

    private func handleHotKeyPressed() {
        guard isEnabled, !isPausedForRecording else { return }
        onTrigger?()
    }
}
