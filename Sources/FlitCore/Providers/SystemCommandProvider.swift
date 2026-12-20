@preconcurrency import AppKit
import Foundation

/// Exposes standalone macOS system actions (`Sleep`, `Lock Screen`, `Restart`, `Shut Down`,
/// `Log Out`, `Empty Trash`, `Toggle Appearance`, `Mute Toggle`, `Screen Saver`).
public final class SystemCommandProvider: ActionProvider, Sendable {
    public typealias CommandExecutor = @Sendable (SystemCommand) async throws -> ExecutionFeedback

    public struct CommandDefinition: Sendable, Hashable {
        public let actionID: String
        public let command: SystemCommand
        public let title: String
        public let aliases: [String]
        public let subtitle: String
        public let sfSymbol: String
        public let isDestructive: Bool
        public let basePriority: Int
    }

    public static let definitions: [CommandDefinition] = [
        CommandDefinition(
            actionID: "system-sleep",
            command: .sleep,
            title: "Sleep",
            aliases: ["suspend", "nap"],
            subtitle: "Put this Mac to sleep",
            sfSymbol: "moon.zzz",
            isDestructive: false,
            basePriority: 65
        ),
        CommandDefinition(
            actionID: "system-lock-screen",
            command: .lockScreen,
            title: "Lock Screen",
            aliases: ["lock"],
            subtitle: "Lock the current macOS session",
            sfSymbol: "lock",
            isDestructive: false,
            basePriority: 68
        ),
        CommandDefinition(
            actionID: "system-restart",
            command: .restart,
            title: "Restart",
            aliases: ["reboot"],
            subtitle: "Restart this Mac",
            sfSymbol: "arrow.clockwise",
            isDestructive: true,
            basePriority: 52
        ),
        CommandDefinition(
            actionID: "system-shut-down",
            command: .shutDown,
            title: "Shut Down",
            aliases: ["shutdown", "power off", "turn off"],
            subtitle: "Shut down this Mac",
            sfSymbol: "power",
            isDestructive: true,
            basePriority: 50
        ),
        CommandDefinition(
            actionID: "system-log-out",
            command: .logOut,
            title: "Log Out",
            aliases: ["logout", "sign out"],
            subtitle: "Log out of the current macOS user",
            sfSymbol: "rectangle.portrait.and.arrow.right",
            isDestructive: true,
            basePriority: 48
        ),
        CommandDefinition(
            actionID: "system-empty-trash",
            command: .emptyTrash,
            title: "Empty Trash",
            aliases: ["trash", "clear trash"],
            subtitle: "Empty the Finder Trash",
            sfSymbol: "trash",
            isDestructive: false,
            basePriority: 58
        ),
        CommandDefinition(
            actionID: "system-toggle-appearance",
            command: .toggleDarkMode,
            title: "Toggle Appearance",
            aliases: ["dark mode", "light mode", "theme", "appearance"],
            subtitle: "Switch between Dark and Light mode",
            sfSymbol: "circle.lefthalf.filled",
            isDestructive: false,
            basePriority: 66
        ),
        CommandDefinition(
            actionID: "system-mute-toggle",
            command: .muteToggle,
            title: "Mute Toggle",
            aliases: ["mute", "silence", "sound"],
            subtitle: "Toggle system audio output mute",
            sfSymbol: "speaker.slash",
            isDestructive: false,
            basePriority: 64
        ),
        CommandDefinition(
            actionID: "system-screen-saver",
            command: .screenSaver,
            title: "Screen Saver",
            aliases: ["screensaver"],
            subtitle: "Start the macOS screen saver",
            sfSymbol: "sparkles.tv",
            isDestructive: false,
            basePriority: 55
        )
    ]

    public let id: String = "SystemCommandProvider"

    private let confirmDestructive: (@Sendable (SystemCommand) async -> Bool)?
    private let executor: CommandExecutor?

    public init(
        confirmDestructive: (@Sendable (SystemCommand) async -> Bool)? = nil,
        executor: CommandExecutor? = nil
    ) {
        self.confirmDestructive = confirmDestructive
        self.executor = executor
    }

    public static func definition(for actionID: String) -> CommandDefinition? {
        definitions.first { $0.actionID == actionID }
    }

    public static func definition(for command: SystemCommand) -> CommandDefinition? {
        definitions.first { $0.command == command }
    }

    // MARK: - ActionProvider

    public func actions() -> [FlitAction] {
        Self.definitions.map { def in
            FlitAction(
                id: def.actionID,
                title: def.title,
                aliases: def.aliases,
                subtitle: def.subtitle,
                kind: .systemCommand,
                icon: .sfSymbol(name: def.sfSymbol),
                requiresTarget: false,
                placeholder: def.title,
                providerID: id,
                basePriority: def.basePriority
            )
        }
    }

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        []
    }

    public func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        let command: SystemCommand
        if let target, case .systemCommand(let targetCommand) = target.payload {
            command = targetCommand
        } else if let def = Self.definition(for: action.id) {
            command = def.command
        } else {
            throw FlitActionError.actionNotFound(actionID: action.id)
        }

        let definition = Self.definition(for: command)
        if definition?.isDestructive == true, let confirmDestructive {
            let approved = await confirmDestructive(command)
            guard approved else {
                return .info("Cancelled \(definition?.title ?? action.title).", shouldDismiss: false)
            }
        }

        if let executor {
            return try await executor(command)
        }

        return try await Task.detached(priority: .userInitiated) {
            try Self.performSystemCommand(command)
        }.value
    }

    // MARK: - Built-in Execution

    private static func performSystemCommand(_ command: SystemCommand) throws -> ExecutionFeedback {
        switch command {
        case .sleep:
            if runAppleScript(#"tell application "System Events" to sleep"#).succeeded {
                return .success("Putting Mac to sleep")
            }
            try runProcess(executable: "/usr/bin/pmset", arguments: ["sleepnow"])
            return .success("Putting Mac to sleep")

        case .lockScreen:
            let scriptResult = runAppleScript(
                #"tell application "System Events" to keystroke "q" using {command down, control down}"#
            )
            if scriptResult.succeeded {
                return .success("Screen locked")
            }
            try runProcess(executable: "/usr/bin/pmset", arguments: ["displaysleepnow"])
            return .success("Screen locked")

        case .restart:
            let result = runAppleScript(#"tell application "System Events" to restart"#)
            guard result.succeeded else {
                throw FlitActionError.executionFailed(result.errorMessage ?? "Could not restart Mac.")
            }
            return .success("Restarting Mac")

        case .shutDown:
            let result = runAppleScript(#"tell application "System Events" to shut down"#)
            guard result.succeeded else {
                throw FlitActionError.executionFailed(result.errorMessage ?? "Could not shut down Mac.")
            }
            return .success("Shutting down Mac")

        case .logOut:
            let result = runAppleScript(#"tell application "System Events" to log out"#)
            guard result.succeeded else {
                throw FlitActionError.executionFailed(result.errorMessage ?? "Could not log out.")
            }
            return .success("Logging out")

        case .emptyTrash:
            let result = runAppleScript(#"tell application "Finder" to empty trash"#)
            guard result.succeeded else {
                throw FlitActionError.executionFailed(result.errorMessage ?? "Could not empty Trash.")
            }
            return .success("Trash emptied")

        case .toggleDarkMode:
            let result = runAppleScript(
                """
                tell application "System Events"
                    tell appearance preferences
                        set dark mode to not dark mode
                        return dark mode
                    end tell
                end tell
                """
            )
            guard result.succeeded else {
                throw FlitActionError.executionFailed(result.errorMessage ?? "Could not toggle appearance.")
            }
            if let isDark = result.descriptor?.booleanValue {
                return .success(isDark ? "Switched to Dark Mode" : "Switched to Light Mode")
            }
            return .success("Toggled appearance")

        case .muteToggle:
            let result = runAppleScript(
                """
                set currentMuted to output muted of (get volume settings)
                set nextMuted to not currentMuted
                set volume output muted nextMuted
                return nextMuted
                """
            )
            guard result.succeeded else {
                throw FlitActionError.executionFailed(result.errorMessage ?? "Could not toggle mute.")
            }
            if let isMuted = result.descriptor?.booleanValue {
                return .success(isMuted ? "Audio muted" : "Audio unmuted")
            }
            return .success("Toggled audio mute")

        case .screenSaver:
            let engineURL = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
            if FileManager.default.fileExists(atPath: engineURL.path) {
                let opened = NSWorkspace.shared.open(engineURL)
                if opened {
                    return .success("Screen saver started")
                }
            }
            let result = runAppleScript(#"tell application "System Events" to start current screen saver"#)
            guard result.succeeded else {
                throw FlitActionError.executionFailed(result.errorMessage ?? "Could not start screen saver.")
            }
            return .success("Screen saver started")
        }
    }

    private struct AppleScriptResult {
        let succeeded: Bool
        let descriptor: NSAppleEventDescriptor?
        let errorMessage: String?
    }

    private static func runAppleScript(_ source: String) -> AppleScriptResult {
        guard let script = NSAppleScript(source: source) else {
            return AppleScriptResult(succeeded: false, descriptor: nil, errorMessage: "Invalid AppleScript.")
        }
        var errorInfo: NSDictionary?
        let descriptor = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = (errorInfo[NSAppleScript.errorMessage] as? String)
                ?? (errorInfo[NSAppleScript.errorBriefMessage] as? String)
                ?? "AppleScript execution failed."
            return AppleScriptResult(succeeded: false, descriptor: nil, errorMessage: message)
        }
        return AppleScriptResult(succeeded: true, descriptor: descriptor, errorMessage: nil)
    }

    private static func runProcess(executable: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = Pipe()

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw FlitActionError.executionFailed(
                (errText?.isEmpty == false ? errText : nil)
                    ?? "\(executable) exited with status \(process.terminationStatus)."
            )
        }
    }
}
