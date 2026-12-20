@preconcurrency import AppKit
import Foundation

/// Abstraction over reading the current Finder selection and active folder so
/// `FinderContextProvider` can be unit tested cleanly without driving Finder.
public protocol FinderContextQuerying: Sendable {
    func selectedURLs() async -> [URL]
    func activeFolderURL() async -> URL?
}

/// Queries Finder via `NSAppleScript` off the main actor, failing gracefully with
/// `[]` / `nil` if Finder is not running, has no selection, or Automation permission is denied.
public struct AppleScriptFinderContext: FinderContextQuerying, Sendable {
    private static let finderBundleID = "com.apple.finder"

    public init() {}

    public func selectedURLs() async -> [URL] {
        await Task.detached(priority: .userInitiated) {
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.finderBundleID).isEmpty else {
                return []
            }

            let source = """
            tell application "Finder"
                set theSelection to selection as alias list
                set outPaths to {}
                repeat with anItem in theSelection
                    set end of outPaths to POSIX path of anItem
                end repeat
                return outPaths
            end tell
            """

            guard let descriptor = Self.runAppleScript(source) else {
                return []
            }

            return Self.extractPaths(from: descriptor).map {
                URL(fileURLWithPath: $0).standardizedFileURL
            }
        }.value
    }

    public func activeFolderURL() async -> URL? {
        await Task.detached(priority: .userInitiated) {
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.finderBundleID).isEmpty else {
                return nil
            }

            let source = """
            tell application "Finder"
                if (count of Finder windows) > 0 then
                    return POSIX path of (target of front Finder window as alias)
                else
                    return POSIX path of (insertion location as alias)
                end if
            end tell
            """

            guard let descriptor = Self.runAppleScript(source),
                  let path = descriptor.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !path.isEmpty else {
                return nil
            }

            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }.value
    }

    private static func runAppleScript(_ source: String) -> NSAppleEventDescriptor? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var errorInfo: NSDictionary?
        let descriptor = script.executeAndReturnError(&errorInfo)
        if errorInfo != nil {
            return nil
        }
        return descriptor
    }

    private static func extractPaths(from descriptor: NSAppleEventDescriptor) -> [String] {
        if descriptor.numberOfItems > 0 {
            var paths: [String] = []
            paths.reserveCapacity(descriptor.numberOfItems)
            for index in 1...descriptor.numberOfItems {
                if let item = descriptor.atIndex(index)?.stringValue, !item.isEmpty {
                    paths.append(item)
                }
            }
            return paths
        }
        if let single = descriptor.stringValue, !single.isEmpty {
            return [single]
        }
        return []
    }
}

/// Exposes context-aware Finder actions (`Open with`, `Move to`, `Copy path`).
public final class FinderContextProvider: ActionProvider, Sendable {
    public static let openWithActionID = "open-with"
    public static let moveToActionID = "move-to"
    public static let copyPathActionID = "copy-path"

    public let id: String = "FinderContextProvider"
    public let appIndex: AppIndexProvider
    public let finderContext: any FinderContextQuerying

    private let customDestinationRoots: [DestinationRoot]?
    private let copyHandler: (@Sendable (String) async -> Void)?
    private let openWithHandler: (@Sendable ([URL], URL) async throws -> Void)?
    private let openAppHandler: (@Sendable (URL) async throws -> Void)?

    public struct DestinationRoot: Sendable, Hashable {
        public let title: String
        public let url: URL
        public let isTrash: Bool
        public let includeSubfolders: Bool

        public init(title: String, url: URL, isTrash: Bool = false, includeSubfolders: Bool = false) {
            self.title = title
            self.url = url.standardizedFileURL
            self.isTrash = isTrash
            self.includeSubfolders = includeSubfolders
        }
    }

    public init(
        appIndex: AppIndexProvider = AppIndexProvider(),
        finderContext: any FinderContextQuerying = AppleScriptFinderContext(),
        destinationRoots: [DestinationRoot]? = nil,
        copyHandler: (@Sendable (String) async -> Void)? = nil,
        openWithHandler: (@Sendable ([URL], URL) async throws -> Void)? = nil,
        openAppHandler: (@Sendable (URL) async throws -> Void)? = nil
    ) {
        self.appIndex = appIndex
        self.finderContext = finderContext
        self.customDestinationRoots = destinationRoots
        self.copyHandler = copyHandler
        self.openWithHandler = openWithHandler
        self.openAppHandler = openAppHandler
    }

    // MARK: - ActionProvider

    public func actions() -> [FlitAction] {
        [
            FlitAction(
                id: Self.openWithActionID,
                title: "Open with",
                aliases: ["with", "ow"],
                subtitle: "Open Finder selection with an application",
                kind: .openWith,
                icon: .sfSymbol(name: "square.and.arrow.up.on.square"),
                requiresTarget: true,
                placeholder: "Application...",
                providerID: id,
                basePriority: 88
            ),
            FlitAction(
                id: Self.moveToActionID,
                title: "Move to",
                aliases: ["mv", "move"],
                subtitle: "Move Finder selection to a folder",
                kind: .openFile,
                icon: .sfSymbol(name: "folder"),
                requiresTarget: true,
                placeholder: "Folder...",
                providerID: id,
                basePriority: 84
            ),
            FlitAction(
                id: Self.copyPathActionID,
                title: "Copy path",
                aliases: ["path", "cp", "pwd"],
                subtitle: "Copy POSIX path of Finder selection or active folder",
                kind: .revealInFinder,
                icon: .sfSymbol(name: "doc.on.clipboard"),
                requiresTarget: false,
                placeholder: "Copy path...",
                providerID: id,
                basePriority: 80
            )
        ]
    }

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        switch action.id {
        case Self.openWithActionID:
            return await appIndex.appTargets(query: query, limit: 60)
        case Self.moveToActionID:
            return await moveDestinationTargets(query: query)
        case Self.copyPathActionID:
            return await copyPathTargets(query: query)
        default:
            return []
        }
    }

    public func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        switch action.id {
        case Self.openWithActionID:
            return try await executeOpenWith(action: action, target: target)
        case Self.moveToActionID:
            return try await executeMoveTo(action: action, target: target)
        case Self.copyPathActionID:
            return try await executeCopyPath(target: target)
        default:
            throw FlitActionError.actionNotFound(actionID: action.id)
        }
    }

    // MARK: - Open With

    private func executeOpenWith(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        guard let target else {
            throw FlitActionError.missingTarget(actionTitle: action.title)
        }
        guard case .appURL(let appURL) = target.payload else {
            throw FlitActionError.invalidPayload(expected: "appURL")
        }

        let selected = await finderContext.selectedURLs()
        if selected.isEmpty {
            if let openAppHandler {
                try await openAppHandler(appURL)
            } else {
                let config = NSWorkspace.OpenConfiguration()
                _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            }
            return .success("Opened \(target.title) (no Finder selection)")
        }

        if let openWithHandler {
            try await openWithHandler(selected, appURL)
        } else {
            let config = NSWorkspace.OpenConfiguration()
            _ = try await NSWorkspace.shared.open(selected, withApplicationAt: appURL, configuration: config)
        }

        if selected.count == 1 {
            return .success("Opened \(selected[0].lastPathComponent) with \(target.title)")
        }
        return .success("Opened \(selected.count) items with \(target.title)")
    }

    // MARK: - Move To

    private func moveDestinationTargets(query: String) async -> [TargetItem] {
        let roots = customDestinationRoots ?? Self.defaultDestinationRoots()
        let destinations = await Task.detached(priority: .userInitiated) {
            Self.collectDestinationCandidates(from: roots)
        }.value

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var items: [TargetItem] = []
        items.reserveCapacity(destinations.count)

        for (index, candidate) in destinations.enumerated() {
            if trimmed.isEmpty {
                items.append(
                    TargetItem(
                        id: "dest:\(candidate.url.path)",
                        title: candidate.title,
                        subtitle: candidate.subtitle,
                        kindHint: candidate.isTrash ? "Trash" : (candidate.isRoot ? "Folder" : "Subfolder"),
                        icon: candidate.isTrash ? .sfSymbol(name: "trash") : .filePath(candidate.url.path),
                        payload: .folderURL(candidate.url),
                        matchScore: Double(destinations.count - index) + (candidate.isRoot ? 50 : 0),
                        matchedRanges: []
                    )
                )
            } else if let best = FuzzyMatcher.matchBest(
                query: trimmed,
                title: candidate.title,
                aliases: candidate.aliases,
                subtitle: candidate.subtitle
            ) {
                let score = best.result.score + (candidate.isRoot ? 18 : 0)
                items.append(
                    TargetItem(
                        id: "dest:\(candidate.url.path)",
                        title: candidate.title,
                        subtitle: candidate.subtitle,
                        kindHint: candidate.isTrash ? "Trash" : "Folder",
                        icon: candidate.isTrash ? .sfSymbol(name: "trash") : .filePath(candidate.url.path),
                        payload: .folderURL(candidate.url),
                        matchScore: score,
                        matchedRanges: best.matchedTitle ? best.result.matchedRanges : []
                    )
                )
            }
        }

        items.sort { lhs, rhs in
            if lhs.matchScore != rhs.matchScore {
                return lhs.matchScore > rhs.matchScore
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        return Array(items.prefix(60))
    }

    private func executeMoveTo(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        guard let target else {
            throw FlitActionError.missingTarget(actionTitle: action.title)
        }
        guard case .folderURL(let destinationURL) = target.payload else {
            throw FlitActionError.invalidPayload(expected: "folderURL")
        }

        let selected = await finderContext.selectedURLs()
        guard !selected.isEmpty else {
            return .warning("No files selected in Finder.", shouldDismiss: false)
        }

        let trashURL = (customDestinationRoots?.first(where: \.isTrash)?.url) ?? Self.defaultTrashURL()
        let isTrash = destinationURL.standardizedFileURL.path == trashURL.standardizedFileURL.path
            || target.id == "dest:\(trashURL.standardizedFileURL.path)"

        var movedCount = 0
        var lastRenamedName: String?
        var errors: [String] = []
        let fileManager = FileManager.default

        for source in selected {
            let standardizedSource = source.standardizedFileURL
            guard fileManager.fileExists(atPath: standardizedSource.path) else {
                errors.append("\(standardizedSource.lastPathComponent) not found")
                continue
            }

            do {
                if isTrash {
                    try fileManager.trashItem(at: standardizedSource, resultingItemURL: nil)
                    movedCount += 1
                } else {
                    let standardizedDestDir = destinationURL.standardizedFileURL
                    if standardizedSource.deletingLastPathComponent().path == standardizedDestDir.path {
                        continue
                    }
                    let uniqueDestination = Self.uniqueDestinationURL(
                        for: standardizedSource,
                        in: standardizedDestDir,
                        fileManager: fileManager
                    )
                    try fileManager.moveItem(at: standardizedSource, to: uniqueDestination)
                    movedCount += 1
                    if uniqueDestination.lastPathComponent != standardizedSource.lastPathComponent {
                        lastRenamedName = uniqueDestination.lastPathComponent
                    }
                }
            } catch {
                errors.append("\(standardizedSource.lastPathComponent): \(error.localizedDescription)")
            }
        }

        if movedCount == 0 && !errors.isEmpty {
            return .error(errors.first ?? "Failed to move selection.", shouldDismiss: false)
        }
        if movedCount == 0 {
            return .info("Items are already in \(target.title).", shouldDismiss: true)
        }

        let destinationName = isTrash ? "Trash" : target.title
        var message: String
        if movedCount == 1, let first = selected.first {
            if let renamed = lastRenamedName {
                message = "Moved \(first.lastPathComponent) to \(destinationName) (as \(renamed))"
            } else {
                message = "Moved \(first.lastPathComponent) to \(destinationName)"
            }
        } else {
            message = "Moved \(movedCount) items to \(destinationName)"
        }

        if !errors.isEmpty {
            message += " (\(errors.count) failed)"
            return .warning(message, shouldDismiss: true)
        }
        return .success(message)
    }

    // MARK: - Copy Path

    private func copyPathTargets(query: String) async -> [TargetItem] {
        let selected = await finderContext.selectedURLs()
        var urls = selected
        if urls.isEmpty, let active = await finderContext.activeFolderURL() {
            urls = [active]
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [TargetItem] = []

        for url in urls {
            let title = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
            let subtitle = url.path
            if trimmed.isEmpty {
                results.append(
                    TargetItem(
                        id: "path:\(url.path)",
                        title: title,
                        subtitle: subtitle,
                        kindHint: "Path",
                        icon: .filePath(url.path),
                        payload: .text(url.path),
                        matchScore: 0,
                        matchedRanges: []
                    )
                )
            } else if let best = FuzzyMatcher.matchBest(query: trimmed, title: title, subtitle: subtitle) {
                results.append(
                    TargetItem(
                        id: "path:\(url.path)",
                        title: title,
                        subtitle: subtitle,
                        kindHint: "Path",
                        icon: .filePath(url.path),
                        payload: .text(url.path),
                        matchScore: best.result.score,
                        matchedRanges: best.matchedTitle ? best.result.matchedRanges : []
                    )
                )
            }
        }

        results.sort { $0.matchScore > $1.matchScore }
        return results
    }

    private func executeCopyPath(target: TargetItem?) async throws -> ExecutionFeedback {
        let textToCopy: String
        let summaryLabel: String

        if let target {
            switch target.payload {
            case .fileURL(let url), .folderURL(let url), .appURL(let url):
                textToCopy = url.path
                summaryLabel = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
            case .text(let value):
                textToCopy = value
                summaryLabel = URL(fileURLWithPath: value).lastPathComponent
            default:
                throw FlitActionError.invalidPayload(expected: "fileURL, folderURL, appURL, or text")
            }
        } else {
            let selected = await finderContext.selectedURLs()
            if !selected.isEmpty {
                textToCopy = selected.map(\.path).joined(separator: "\n")
                summaryLabel = selected.count == 1 ? selected[0].lastPathComponent : "\(selected.count) paths"
            } else if let activeFolder = await finderContext.activeFolderURL() {
                textToCopy = activeFolder.path
                summaryLabel = activeFolder.lastPathComponent.isEmpty ? activeFolder.path : activeFolder.lastPathComponent
            } else {
                return .warning("No Finder selection or open window.", shouldDismiss: false)
            }
        }

        if let copyHandler {
            await copyHandler(textToCopy)
        } else {
            await MainActor.run {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(textToCopy, forType: .string)
            }
        }

        return .success("Copied path: \(summaryLabel)")
    }

    // MARK: - Destination Helpers

    private struct DestinationCandidate: Sendable {
        let title: String
        let subtitle: String
        let url: URL
        let aliases: [String]
        let isTrash: Bool
        let isRoot: Bool
    }

    public static func defaultTrashURL() -> URL {
        if let trash = try? FileManager.default.url(
            for: .trashDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) {
            return trash.standardizedFileURL
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash", isDirectory: true)
            .standardizedFileURL
    }

    public static func defaultDestinationRoots() -> [DestinationRoot] {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let trash = defaultTrashURL()
        return [
            DestinationRoot(title: "Desktop", url: home.appendingPathComponent("Desktop", isDirectory: true), includeSubfolders: true),
            DestinationRoot(title: "Downloads", url: home.appendingPathComponent("Downloads", isDirectory: true), includeSubfolders: true),
            DestinationRoot(title: "Documents", url: home.appendingPathComponent("Documents", isDirectory: true), includeSubfolders: true),
            DestinationRoot(title: "Home", url: home, includeSubfolders: true),
            DestinationRoot(title: "Movies", url: home.appendingPathComponent("Movies", isDirectory: true)),
            DestinationRoot(title: "Music", url: home.appendingPathComponent("Music", isDirectory: true)),
            DestinationRoot(title: "Pictures", url: home.appendingPathComponent("Pictures", isDirectory: true)),
            DestinationRoot(title: "Applications", url: URL(fileURLWithPath: "/Applications", isDirectory: true)),
            DestinationRoot(title: "Trash", url: trash, isTrash: true)
        ]
    }

    private static func collectDestinationCandidates(from roots: [DestinationRoot]) -> [DestinationCandidate] {
        let fileManager = FileManager.default
        let homePath = fileManager.homeDirectoryForCurrentUser.standardizedFileURL.path
        var seen = Set<String>()
        var candidates: [DestinationCandidate] = []

        for root in roots {
            let rootPath = root.url.path
            if !seen.contains(rootPath) && (root.isTrash || fileManager.fileExists(atPath: rootPath)) {
                seen.insert(rootPath)
                let subtitle = abbreviate(rootPath, homePath: homePath)
                candidates.append(
                    DestinationCandidate(
                        title: root.title,
                        subtitle: subtitle,
                        url: root.url,
                        aliases: root.isTrash ? ["bin", "delete", "garbage"] : [],
                        isTrash: root.isTrash,
                        isRoot: true
                    )
                )
            }
        }

        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        for root in roots where root.includeSubfolders {
            guard let children = try? fileManager.contentsOfDirectory(
                at: root.url,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            let sortedChildren = children.sorted {
                $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
            }

            for child in sortedChildren {
                let standardized = child.standardizedFileURL
                let path = standardized.path
                guard !seen.contains(path) else { continue }
                let values = try? standardized.resourceValues(forKeys: Set(keys))
                guard values?.isDirectory == true, values?.isPackage != true else { continue }

                seen.insert(path)
                candidates.append(
                    DestinationCandidate(
                        title: standardized.lastPathComponent,
                        subtitle: root.title,
                        url: standardized,
                        aliases: [],
                        isTrash: false,
                        isRoot: false
                    )
                )
            }
        }

        return candidates
    }

    /// Computes a collision-free destination URL inside `directory` without overwriting existing files.
    public static func uniqueDestinationURL(
        for source: URL,
        in directory: URL,
        fileManager: FileManager = .default
    ) -> URL {
        let originalName = source.lastPathComponent
        let initial = directory.appendingPathComponent(originalName)
        guard fileManager.fileExists(atPath: initial.path) else {
            return initial
        }

        let isDirectory = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let ext = isDirectory ? "" : source.pathExtension
        let stem = ext.isEmpty ? originalName : source.deletingPathExtension().lastPathComponent

        var counter = 2
        while counter < 10_000 {
            let candidateName = ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }

        let fallbackName = ext.isEmpty
            ? "\(stem)-\(UUID().uuidString)"
            : "\(stem)-\(UUID().uuidString).\(ext)"
        return directory.appendingPathComponent(fallbackName)
    }

    private static func abbreviate(_ path: String, homePath: String) -> String {
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") {
            return "~" + path.dropFirst(homePath.count)
        }
        return path
    }
}
