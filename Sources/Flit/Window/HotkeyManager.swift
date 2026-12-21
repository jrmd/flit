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
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Quote: return "'"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "Key \(keyCode)"
        }
    }

    // MARK: - Persistence

    public static let userDefaultsKey = "flit.hotkeyShortcut"

    public static func load(from defaults: UserDefaults = .standard) -> HotkeyShortcut {
        loadOptional(forKey: userDefaultsKey, from: defaults) ?? .optionSpace
    }

    public func save(to defaults: UserDefaults = .standard) {
        Self.saveOptional(self, forKey: Self.userDefaultsKey, to: defaults)
    }

    public static func loadOptional(forKey key: String, from defaults: UserDefaults = .standard) -> HotkeyShortcut? {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(HotkeyShortcut.self, from: data) else {
            return nil
        }
        return decoded
    }

    public static func saveOptional(_ shortcut: HotkeyShortcut?, forKey key: String, to defaults: UserDefaults = .standard) {
        if let shortcut, let data = try? JSONEncoder().encode(shortcut) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Configurable global hotkey slots managed by `HotkeyManager`.
public enum HotkeySlot: UInt32, CaseIterable, Sendable, Hashable, Codable, Identifiable {
    case launcher = 1
    case clipboard = 2
    case emoji = 3

    public var id: UInt32 { rawValue }

    public var userDefaultsKey: String {
        switch self {
        case .launcher: HotkeyShortcut.userDefaultsKey
        case .clipboard: "flit.clipboardHotkeyShortcut"
        case .emoji: "flit.emojiHotkeyShortcut"
        }
    }

    public var displayName: String {
        switch self {
        case .launcher: "Toggle launcher"
        case .clipboard: "Open Clipboard"
        case .emoji: "Open Emojis"
        }
    }
}

/// Manages configurable global hotkeys using a single Carbon `EventHandlerRef` and `RegisterEventHotKey`.
@MainActor
@Observable
public final class HotkeyManager {
    public static let shared = HotkeyManager()

    private static let hotKeySignature: OSType = 0x464C_4954 // "FLIT"

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [HotkeySlot: EventHotKeyRef] = [:]
    private var handlers: [HotkeySlot: @MainActor () -> Void] = [:]
    private var isPausedForRecording: Bool = false

    public private(set) var isEnabled: Bool = true
    public private(set) var shortcuts: [HotkeySlot: HotkeyShortcut]
    public private(set) var lastRegistrationStatus: OSStatus = noErr
    public private(set) var conflictMessages: [HotkeySlot: String] = [:]

    /// Convenience accessor for the primary launcher hotkey.
    public var shortcut: HotkeyShortcut {
        shortcuts[.launcher] ?? .optionSpace
    }

    /// Convenience accessor for the primary launcher conflict message.
    public var conflictMessage: String? {
        conflictMessages[.launcher]
    }

    private init() {
        var initial: [HotkeySlot: HotkeyShortcut] = [
            .launcher: HotkeyShortcut.load()
        ]
        if let clipboard = HotkeyShortcut.loadOptional(forKey: HotkeySlot.clipboard.userDefaultsKey) {
            initial[.clipboard] = clipboard
        }
        if let emoji = HotkeyShortcut.loadOptional(forKey: HotkeySlot.emoji.userDefaultsKey) {
            initial[.emoji] = emoji
        }
        self.shortcuts = initial
    }

    public func shortcut(for slot: HotkeySlot) -> HotkeyShortcut? {
        shortcuts[slot]
    }

    public func conflictMessage(for slot: HotkeySlot) -> String? {
        conflictMessages[slot]
    }

    public func register(
        shortcut: HotkeyShortcut? = nil,
        enabled: Bool = true,
        handler: @escaping @MainActor () -> Void
    ) {
        self.isEnabled = enabled
        let resolvedShortcut = shortcut ?? self.shortcut
        register(slot: .launcher, shortcut: resolvedShortcut, handler: handler)
    }

    public func register(
        slot: HotkeySlot,
        shortcut: HotkeyShortcut?,
        handler: @escaping @MainActor () -> Void
    ) {
        if let shortcut {
            shortcuts[slot] = shortcut
        } else if slot != .launcher {
            shortcuts.removeValue(forKey: slot)
        }
        handlers[slot] = handler

        installEventHandlerIfNeeded()
        applyAllRegistrations()
    }

    /// Rebinds the primary launcher global hotkey live without restarting, persisting the new shortcut.
    @discardableResult
    public func updateShortcut(_ newShortcut: HotkeyShortcut, defaults: UserDefaults = .standard) -> OSStatus {
        updateShortcut(newShortcut, for: .launcher, defaults: defaults)
    }

    /// Rebinds or clears any global hotkey slot live without restarting, persisting the change.
    @discardableResult
    public func updateShortcut(
        _ newShortcut: HotkeyShortcut?,
        for slot: HotkeySlot,
        defaults: UserDefaults = .standard
    ) -> OSStatus {
        if let newShortcut {
            shortcuts[slot] = newShortcut
            HotkeyShortcut.saveOptional(newShortcut, forKey: slot.userDefaultsKey, to: defaults)
        } else {
            guard slot != .launcher else { return lastRegistrationStatus }
            shortcuts.removeValue(forKey: slot)
            HotkeyShortcut.saveOptional(nil, forKey: slot.userDefaultsKey, to: defaults)
        }
        return applyAllRegistrations()
    }

    public func setEnabled(_ enabled: Bool) {
        self.isEnabled = enabled
        applyAllRegistrations()
    }

    /// Temporarily unregisters all active Carbon hotkeys while the user records a new shortcut.
    public func pauseForRecording() {
        isPausedForRecording = true
        unregisterHotKeysOnly()
    }

    /// Resumes registering active shortcuts after recording ends or is canceled.
    public func resumeAfterRecording() {
        isPausedForRecording = false
        applyAllRegistrations()
    }

    public func unregister() {
        unregisterHotKeysOnly()
        if let handlerRef = eventHandlerRef {
            RemoveEventHandler(handlerRef)
            eventHandlerRef = nil
        }
    }

    @discardableResult
    private func applyAllRegistrations() -> OSStatus {
        installEventHandlerIfNeeded()
        unregisterHotKeysOnly()
        conflictMessages = [:]

        guard isEnabled, !isPausedForRecording else {
            lastRegistrationStatus = noErr
            return noErr
        }

        struct Combo: Hashable {
            let keyCode: UInt32
            let modifiers: UInt32
        }

        var claimedCombos: [Combo: HotkeySlot] = [:]
        var overallStatus: OSStatus = noErr

        for slot in HotkeySlot.allCases {
            guard let shortcut = shortcuts[slot], handlers[slot] != nil else {
                continue
            }

            let combo = Combo(keyCode: shortcut.keyCode, modifiers: shortcut.carbonModifiers)
            if let earlierSlot = claimedCombos[combo] {
                conflictMessages[slot] = "\(shortcut.displayString) is already assigned to \(earlierSlot.displayName)."
                continue
            }
            claimedCombos[combo] = slot

            let id = EventHotKeyID(signature: Self.hotKeySignature, id: slot.rawValue)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                shortcut.keyCode,
                shortcut.carbonModifiers,
                id,
                GetApplicationEventTarget(),
                0,
                &ref
            )

            if let ref {
                hotKeyRefs[slot] = ref
            }

            if slot == .launcher {
                overallStatus = status
            } else if overallStatus == noErr && status != noErr {
                overallStatus = status
            }

            if status != noErr {
                if shortcut.isCommandSpace {
                    conflictMessages[slot] = "⌘ Space is already claimed by Spotlight. Disable it in System Settings → Keyboard → Keyboard Shortcuts → Spotlight, then retry."
                } else {
                    conflictMessages[slot] = "\(shortcut.displayString) could not be registered (error \(status)). Choose another shortcut."
                }
            } else if shortcut.isCommandSpace && ref == nil {
                conflictMessages[slot] = "⌘ Space may be claimed by Spotlight. Disable Spotlight's shortcut in System Settings → Keyboard → Keyboard Shortcuts."
            }
        }

        lastRegistrationStatus = overallStatus
        return overallStatus
    }

    private func unregisterHotKeysOnly() {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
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
                  let slot = HotkeySlot(rawValue: hotKeyID.id) else {
                return OSStatus(eventNotHandledErr)
            }

            Task { @MainActor in
                HotkeyManager.shared.handleHotKeyPressed(slot: slot)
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

    private func handleHotKeyPressed(slot: HotkeySlot) {
        guard isEnabled, !isPausedForRecording else { return }
        handlers[slot]?()
    }
}
