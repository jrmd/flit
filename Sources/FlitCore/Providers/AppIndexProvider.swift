@preconcurrency import AppKit
import CoreServices
import Foundation
import os

/// Controls where indexed applications appear inside Flit's search flow.
public enum AppSearchScope: String, Sendable, Codable, Hashable, CaseIterable {
    case firstSearchAndOpen
    case openOnly

    public var displayName: String {
        switch self {
        case .firstSearchAndOpen: "First Search"
        case .openOnly: "Open Only"
        }
    }
}

/// Indexes installed macOS applications, currently running apps, and immediate user files/folders
/// for sub-millisecond fuzzy lookup in Flit's `Open` action and `FinderContextProvider.open-with`.
///
/// Uses an `OSAllocatedUnfairLock`-protected snapshot with pre-lowercased search keys so
/// `targets(for:query:)` performs zero filesystem I/O and zero `NSWorkspace` calls per keystroke.
/// Live FSEvents directory watching and `NSWorkspace` launch/terminate observers keep the
/// snapshot automatically up to date when apps are installed, renamed, moved, or removed.
public final class AppIndexProvider: ActionProvider, Sendable {
    public struct IndexedEntry: Identifiable, Sendable, Hashable {
        public enum Kind: String, Sendable, Hashable {
            case app
            case folder
            case file
        }

        public let id: String
        public let name: String
        public let path: String
        public let url: URL
        public let kind: Kind
        public let subtitle: String
        public let kindHint: String
        public let aliases: [String]
        public let bundleIdentifier: String?
        public let isRunning: Bool

        public init(
            id: String,
            name: String,
            path: String,
            url: URL,
            kind: Kind,
            subtitle: String,
            kindHint: String,
            aliases: [String] = [],
            bundleIdentifier: String? = nil,
            isRunning: Bool = false
        ) {
            self.id = id
            self.name = name
            self.path = path
            self.url = url
            self.kind = kind
            self.subtitle = subtitle
            self.kindHint = kindHint
            self.aliases = aliases
            self.bundleIdentifier = bundleIdentifier
            self.isRunning = isRunning
        }
    }

    /// Precomputed search record stored in the immutable snapshot for zero-I/O `<1ms` filtering.
    private struct SearchRecord: Sendable {
        let entry: IndexedEntry
        let baseTarget: TargetItem
        let baseDirectAction: FlitAction?
        let baseEmptyScore: Double
        let appBoost: Double
        let preparedTitle: PreparedSearchEntry
        let preparedAliases: [PreparedSearchEntry]
        let preparedSubtitle: PreparedSearchEntry?

        init(entry: IndexedEntry) {
            self.entry = entry
            let icon: IconSpec
            let payload: TargetPayload
            var emptyScore: Double
            let boost: Double
            let directAction: FlitAction?

            switch entry.kind {
            case .app:
                icon = .appBundle(path: entry.path)
                payload = .appURL(entry.url)
                emptyScore = AppIndexProvider.emptyQueryScore(for: entry)
                // Keep non-empty fuzzy search driven by fuzzy match score, with a light running-app tiebreaker.
                boost = entry.isRunning ? 12 : 8
                directAction = FlitAction(
                    id: "direct-app:\(entry.url.path)",
                    title: entry.name,
                    aliases: entry.aliases,
                    subtitle: entry.isRunning ? "Running" : "App",
                    kind: .launchApp,
                    icon: icon,
                    requiresTarget: false,
                    placeholder: entry.name,
                    providerID: "AppIndexProvider",
                    basePriority: entry.isRunning ? 10 : 0,
                    directPayload: payload
                )
            case .folder:
                icon = .filePath(entry.path)
                payload = .folderURL(entry.url)
                emptyScore = AppIndexProvider.emptyQueryScore(for: entry)
                boost = 4
                directAction = nil
            case .file:
                icon = .filePath(entry.path)
                payload = .fileURL(entry.url)
                emptyScore = AppIndexProvider.emptyQueryScore(for: entry)
                boost = -10
                directAction = nil
            }

            self.baseEmptyScore = emptyScore
            self.appBoost = boost
            self.baseDirectAction = directAction
            self.baseTarget = TargetItem(
                id: entry.id,
                title: entry.name,
                subtitle: entry.subtitle,
                kindHint: entry.kindHint,
                icon: icon,
                payload: payload,
                matchScore: emptyScore,
                matchedRanges: []
            )

            self.preparedTitle = PreparedSearchEntry(entry.name)
            self.preparedAliases = entry.aliases.map(PreparedSearchEntry.init)
            self.preparedSubtitle = entry.subtitle.isEmpty ? nil : PreparedSearchEntry(entry.subtitle)
        }
    }

    private struct IndexState: Sendable {
        var appRecords: [SearchRecord] = []
        var userRecords: [SearchRecord] = []
        var preSortedEmptyTargets: [TargetItem] = []
        var preSortedEmptyAppTargets: [TargetItem] = []
        var appSearchScope: AppSearchScope = .firstSearchAndOpen
        var pluginHiddenAppRules: Set<String> = []
        var lastRefreshedAt: Date?
        var isRefreshing: Bool = false
        var needsRefresh: Bool = false
        var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    }

    /// Weak reference holder retained by FSEvents C callback context to avoid dangling pointers.
    private final class StreamBox: @unchecked Sendable {
        weak var provider: AppIndexProvider?

        init(provider: AppIndexProvider) {
            self.provider = provider
        }
    }

    /// Sendable wrapper for `FSEventStreamRef` (`OpaquePointer` is non-Sendable in Swift 6).
    private final class StreamHandle: @unchecked Sendable {
        let ref: FSEventStreamRef

        init(_ ref: FSEventStreamRef) {
            self.ref = ref
        }

        func invalidateAndRelease() {
            FSEventStreamStop(ref)
            FSEventStreamInvalidate(ref)
            FSEventStreamRelease(ref)
        }
    }

    private struct WatcherState: Sendable {
        var stream: StreamHandle?
        var streamBox: StreamBox?
        var observerTokens: [ObserverToken] = []
        let queue = DispatchQueue(label: "com.flit.appindex.fsevents", qos: .utility)
    }

    private final class ObserverToken: @unchecked Sendable {
        let token: any NSObjectProtocol

        init(_ token: any NSObjectProtocol) {
            self.token = token
        }
    }

    public static let openActionID = "open"

    public let id: String = "AppIndexProvider"
    public let appDirectories: [URL]
    public let userDirectories: [URL]
    public let watchedDirectories: [URL]
    public let includeRunningApps: Bool
    public let maxUserItemsPerDirectory: Int

    private let openHandler: (@Sendable (URL) async throws -> Void)?
    private let enableLiveWatching: Bool
    private let state: OSAllocatedUnfairLock<IndexState>
    private let watcher: OSAllocatedUnfairLock<WatcherState>

    public init(
        appDirectories: [URL] = AppIndexProvider.defaultAppDirectories(),
        userDirectories: [URL] = AppIndexProvider.defaultUserDirectories(),
        watchedDirectories: [URL]? = nil,
        includeRunningApps: Bool = true,
        autoRefreshOnInit: Bool = true,
        enableLiveWatching: Bool = true,
        maxUserItemsPerDirectory: Int = 200,
        appSearchScope: AppSearchScope = .firstSearchAndOpen,
        pluginHiddenApps: [String] = [],
        openHandler: (@Sendable (URL) async throws -> Void)? = nil
    ) {
        self.appDirectories = appDirectories
        self.userDirectories = userDirectories
        self.watchedDirectories = watchedDirectories ?? appDirectories
        self.includeRunningApps = includeRunningApps
        self.enableLiveWatching = enableLiveWatching
        self.maxUserItemsPerDirectory = max(0, maxUserItemsPerDirectory)
        self.openHandler = openHandler
        var initialState = IndexState()
        initialState.appSearchScope = appSearchScope
        initialState.pluginHiddenAppRules = Self.normalizeHiddenAppRules(pluginHiddenApps)
        self.state = OSAllocatedUnfairLock(initialState: initialState)
        self.watcher = OSAllocatedUnfairLock(initialState: WatcherState())

        if enableLiveWatching {
            startWatching()
        }

        if autoRefreshOnInit {
            Task.detached(priority: .utility) { [weak self] in
                await self?.refreshIndex()
            }
        }
    }

    deinit {
        stopWatching()
    }

    // MARK: - Default Directories

    public static func defaultAppDirectories() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true)
        ]
    }

    public static func defaultUserDirectories() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent("Desktop", isDirectory: true),
            home.appendingPathComponent("Downloads", isDirectory: true),
            home.appendingPathComponent("Documents", isDirectory: true)
        ]
    }

    // MARK: - ActionProvider

    public func actions() -> [FlitAction] {
        [
            FlitAction(
                id: Self.openActionID,
                title: "Open",
                aliases: ["launch", "app", "run"],
                subtitle: "Launch an application or open a recent file",
                kind: .launchApp,
                icon: .sfSymbol(name: "arrow.up.forward.app"),
                requiresTarget: true,
                placeholder: "App or file...",
                providerID: id,
                basePriority: 100
            )
        ]
    }

    public func targetsSync(for action: FlitAction, query: String) -> [TargetItem]? {
        guard action.id == Self.openActionID else { return nil }
        let hasIndexed = state.withLock { $0.lastRefreshedAt != nil }
        guard hasIndexed else { return nil }
        let isEmptyQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return searchSnapshot(query: query, includeUserItems: true, limit: isEmptyQuery ? nil : 60)
    }

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        guard action.id == Self.openActionID else { return [] }
        await ensureInitialIndex()
        let isEmptyQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return searchSnapshot(query: query, includeUserItems: true, limit: isEmptyQuery ? nil : 60)
    }

    /// Controls whether apps appear in stage-1 first search or only inside `Open` / `Open with`.
    public var appSearchScope: AppSearchScope {
        get { state.withLock { $0.appSearchScope } }
        set { state.withLock { $0.appSearchScope = newValue } }
    }

    /// Replaces the normalized set of app identifiers/names suppressed from stage-1 search by plugins.
    public func setPluginHiddenApps(_ identifiers: [String]) {
        let normalized = Self.normalizeHiddenAppRules(identifiers)
        state.withLock { $0.pluginHiddenAppRules = normalized }
    }

    /// Returns the currently active normalized plugin hidden-app rule set.
    public func pluginHiddenApps() -> Set<String> {
        state.withLock { $0.pluginHiddenAppRules }
    }

    /// Exact normalized check against bundle ID, display name, `.app` stem, or absolute path.
    public static func matchesHiddenAppRule(_ entry: IndexedEntry, rules: Set<String>) -> Bool {
        guard !rules.isEmpty, entry.kind == .app else { return false }
        let entryPath = entry.path.lowercased()
        let entryName = entry.name.lowercased()
        let entryStem = entry.url.deletingPathExtension().lastPathComponent.lowercased()
        let entryBundleID = entry.bundleIdentifier?.lowercased()

        for rule in rules {
            if rule.hasPrefix("/") {
                if entryPath == rule || entryPath == rule + ".app" {
                    return true
                }
            } else {
                let stemRule = rule.hasSuffix(".app") ? String(rule.dropLast(4)) : rule
                if entryBundleID == rule
                    || entryName == rule
                    || entryName == stemRule
                    || entryStem == stemRule {
                    return true
                }
            }
        }
        return false
    }

    private static func normalizeHiddenAppRules(_ identifiers: [String]) -> Set<String> {
        var normalized = Set<String>()
        normalized.reserveCapacity(identifiers.count)
        for raw in identifiers {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty {
                normalized.insert(trimmed)
            }
        }
        return normalized
    }

    public func directActions(for query: String, limit: Int) -> [ActionMatch] {
        guard limit > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let (appRecords, scope, hiddenRules) = state.withLock {
            ($0.appRecords, $0.appSearchScope, $0.pluginHiddenAppRules)
        }
        guard scope == .firstSearchAndOpen, !appRecords.isEmpty else { return [] }

        let preparedQuery = FuzzyMatcher.prepareQuery(trimmed)
        var matches: [ActionMatch] = []
        matches.reserveCapacity(min(appRecords.count, limit * 2))

        for record in appRecords {
            if !hiddenRules.isEmpty && Self.matchesHiddenAppRule(record.entry, rules: hiddenRules) {
                continue
            }
            guard let directAction = record.baseDirectAction else { continue }
            guard let best = FuzzyMatcher.matchBest(
                preparedQuery: preparedQuery,
                title: record.preparedTitle,
                aliases: record.preparedAliases,
                subtitle: nil
            ) else {
                continue
            }

            let score = best.result.score + (record.entry.isRunning ? 20 : 0)
            matches.append(
                ActionMatch(
                    action: directAction,
                    score: score,
                    matchedRanges: best.matchedTitle ? best.result.matchedRanges : [],
                    matchedAlias: best.matchedAlias
                )
            )
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.action.title.localizedCaseInsensitiveCompare(rhs.action.title) == .orderedAscending
        }

        if matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }

    public func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        let isOpenAction = action.id == Self.openActionID
        let isDirectAppAction = action.id.hasPrefix("direct-app:") || action.directPayload != nil
        guard isOpenAction || isDirectAppAction else {
            throw FlitActionError.actionNotFound(actionID: action.id)
        }

        let payload: TargetPayload
        let label: String
        if let target {
            payload = target.payload
            label = target.title
        } else if let directPayload = action.directPayload {
            payload = directPayload
            label = action.title
        } else {
            throw FlitActionError.missingTarget(actionTitle: action.title)
        }

        let url: URL
        switch payload {
        case .appURL(let appURL):
            url = appURL
        case .fileURL(let fileURL):
            url = fileURL
        case .folderURL(let folderURL):
            url = folderURL
        default:
            throw FlitActionError.invalidPayload(expected: "appURL, fileURL, or folderURL")
        }

        if let openHandler {
            try await openHandler(url)
        } else {
            let opened = await MainActor.run {
                NSWorkspace.shared.open(url)
            }
            guard opened else {
                throw FlitActionError.executionFailed("Could not open \"\(label)\".")
            }
        }

        return .success("Opened \(label)")
    }

    // MARK: - Public Index Helpers

    /// Rebuilds the in-memory app and user-file index off the main actor and atomically swaps
    /// the search snapshot. If another change arrives mid-scan, a follow-up scan runs automatically.
    public func refreshIndex() async {
        let shouldStart = state.withLock { indexState -> Bool in
            if indexState.isRefreshing {
                indexState.needsRefresh = true
                return false
            }
            indexState.isRefreshing = true
            indexState.needsRefresh = false
            return true
        }
        guard shouldStart else {
            await withCheckedContinuation { continuation in
                let resumeNow = state.withLock { indexState -> Bool in
                    if indexState.isRefreshing {
                        indexState.refreshWaiters.append(continuation)
                        return false
                    }
                    return true
                }
                if resumeNow {
                    continuation.resume()
                }
            }
            return
        }

        let appDirs = self.appDirectories
        let userDirs = self.userDirectories
        let includeRunning = self.includeRunningApps
        let maxPerDir = self.maxUserItemsPerDirectory

        while true {
            let (appRecords, userRecords, emptyAll, emptyApps) = await Task.detached(priority: .utility) {
                let runningInfo: (paths: Set<String>, entries: [RunningAppInfo]) = includeRunning
                    ? Self.captureRunningApps()
                    : ([], [])

                let scannedApps = Self.scanApplications(in: appDirs, runningInfo: runningInfo)
                let scannedUserItems = Self.scanUserItems(in: userDirs, maxPerDirectory: maxPerDir)
                let builtAppRecords = scannedApps.map(SearchRecord.init(entry:))
                let builtUserRecords = scannedUserItems.map(SearchRecord.init(entry:))

                let sortedApps = Self.sortEmptyTargets(from: builtAppRecords, limit: nil)
                let sortedAll = Self.sortEmptyTargets(from: builtAppRecords + builtUserRecords, limit: nil)
                return (builtAppRecords, builtUserRecords, sortedAll, sortedApps)
            }.value

            let outcome = state.withLock { indexState -> (shouldLoop: Bool, waiters: [CheckedContinuation<Void, Never>]) in
                indexState.appRecords = appRecords
                indexState.userRecords = userRecords
                indexState.preSortedEmptyTargets = emptyAll
                indexState.preSortedEmptyAppTargets = emptyApps
                indexState.lastRefreshedAt = .now

                if indexState.needsRefresh {
                    indexState.needsRefresh = false
                    return (true, [])
                }
                indexState.isRefreshing = false
                let waiters = indexState.refreshWaiters
                indexState.refreshWaiters = []
                return (false, waiters)
            }

            if !outcome.waiters.isEmpty {
                for waiter in outcome.waiters {
                    waiter.resume()
                }
            }

            if !outcome.shouldLoop {
                break
            }
        }
    }

    /// Returns indexed applications (performing an initial scan if the index has never been built).
    public func indexedApps() async -> [IndexedEntry] {
        await ensureInitialIndex()
        return state.withLock { $0.appRecords.map(\.entry) }
    }

    /// Returns fuzzy-ranked `TargetItem` entries containing only installed/running applications.
    public func appTargets(query: String, limit: Int? = 60) async -> [TargetItem] {
        await ensureInitialIndex()
        return searchSnapshot(query: query, includeUserItems: false, limit: limit)
    }

    /// Stops FSEvents directory watching and removes `NSWorkspace` observers.
    public func stopWatching() {
        let (stream, tokens) = watcher.withLock { state -> (StreamHandle?, [ObserverToken]) in
            let currentStream = state.stream
            let currentTokens = state.observerTokens
            state.stream = nil
            state.streamBox = nil
            state.observerTokens = []
            return (currentStream, currentTokens)
        }

        stream?.invalidateAndRelease()

        if !tokens.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for wrapper in tokens {
                center.removeObserver(wrapper.token)
            }
        }
    }

    /// Starts FSEvents directory watching on `watchedDirectories` and `NSWorkspace` launch/terminate alerts.
    public func startWatching() {
        let existing = watcher.withLock { $0.stream != nil || !$0.observerTokens.isEmpty }
        guard !existing else { return }

        let fileManager = FileManager.default
        let watchPaths = Array(
            Set(
                watchedDirectories
                    .map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
                    .filter { fileManager.fileExists(atPath: $0) }
            )
        ).sorted()

        var streamHandle: StreamHandle?
        var box: StreamBox?
        let queue = watcher.withLock { $0.queue }

        if !watchPaths.isEmpty {
            let retainedBox = StreamBox(provider: self)
            box = retainedBox
            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(retainedBox).toOpaque(),
                retain: { info in
                    guard let info else { return nil }
                    _ = Unmanaged<StreamBox>.fromOpaque(info).retain()
                    return info
                },
                release: { info in
                    guard let info else { return }
                    Unmanaged<StreamBox>.fromOpaque(info).release()
                },
                copyDescription: nil
            )

            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagNoDefer
                    | kFSEventStreamCreateFlagUseCFTypes
            )

            let streamRef = FSEventStreamCreate(
                kCFAllocatorDefault,
                AppIndexProvider.fsEventsCallback,
                &context,
                watchPaths as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.2,
                flags
            )

            if let streamRef {
                FSEventStreamSetDispatchQueue(streamRef, queue)
                FSEventStreamStart(streamRef)
                streamHandle = StreamHandle(streamRef)
            }
        }

        var tokens: [ObserverToken] = []
        if includeRunningApps {
            let center = NSWorkspace.shared.notificationCenter
            let launchToken = center.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.scheduleBackgroundRefresh()
            }
            let terminateToken = center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.scheduleBackgroundRefresh()
            }
            tokens = [ObserverToken(launchToken), ObserverToken(terminateToken)]
        }

        let finalStream = streamHandle
        let finalBox = box
        let finalTokens = tokens
        watcher.withLock { state in
            state.stream = finalStream
            state.streamBox = finalBox
            state.observerTokens = finalTokens
        }
    }

    // MARK: - Private Watching

    private static let fsEventsCallback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, eventFlags, _ in
        guard let info = clientCallBackInfo else { return }
        let box = Unmanaged<StreamBox>.fromOpaque(info).takeUnretainedValue()
        guard let provider = box.provider else { return }

        let relevantFlags = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemCreated
                | kFSEventStreamEventFlagItemRemoved
                | kFSEventStreamEventFlagItemRenamed
                | kFSEventStreamEventFlagItemModified
                | kFSEventStreamEventFlagItemIsDir
                | kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagRootChanged
        )

        var shouldRefresh = false
        let paths = unsafeBitCast(eventPaths, to: NSArray.self)
        for index in 0..<numEvents {
            let flags = eventFlags[index]
            if (flags & relevantFlags) != 0 {
                if let path = paths[index] as? String,
                   path.contains(".app")
                    || (flags & FSEventStreamEventFlags(
                        kFSEventStreamEventFlagItemCreated
                            | kFSEventStreamEventFlagItemRemoved
                            | kFSEventStreamEventFlagItemRenamed
                            | kFSEventStreamEventFlagMustScanSubDirs
                            | kFSEventStreamEventFlagRootChanged
                    )) != 0 {
                    shouldRefresh = true
                    break
                }
            }
        }

        if shouldRefresh {
            provider.scheduleBackgroundRefresh()
        }
    }

    private func scheduleBackgroundRefresh() {
        Task.detached(priority: .utility) { [weak self] in
            await self?.refreshIndex()
        }
    }

    // MARK: - Zero-I/O Snapshot Search

    private func searchSnapshot(
        query: String,
        includeUserItems: Bool,
        limit: Int?
    ) -> [TargetItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        let (appRecords, userRecords, emptyAll, emptyApps) = state.withLock {
            ($0.appRecords, $0.userRecords, $0.preSortedEmptyTargets, $0.preSortedEmptyAppTargets)
        }

        if trimmed.isEmpty {
            let source = includeUserItems ? emptyAll : emptyApps
            if let limit, limit >= 0, source.count > limit {
                return Array(source.prefix(limit))
            }
            return source
        }

        let preparedQuery = FuzzyMatcher.prepareQuery(trimmed)
        var candidates: [TargetItem] = []
        candidates.reserveCapacity(min(appRecords.count + (includeUserItems ? userRecords.count : 0), 64))

        func evaluate(_ records: [SearchRecord]) {
            for record in records {
                // Never match `.app` subtitle ("/Applications") on non-empty queries.
                let searchableSubtitle: PreparedSearchEntry? = record.entry.kind == .app
                    ? nil
                    : record.preparedSubtitle
                guard let best = FuzzyMatcher.matchBest(
                    preparedQuery: preparedQuery,
                    title: record.preparedTitle,
                    aliases: record.preparedAliases,
                    subtitle: searchableSubtitle
                ) else {
                    continue
                }

                var item = record.baseTarget
                item.matchScore = best.result.score + record.appBoost
                item.matchedRanges = best.matchedTitle ? best.result.matchedRanges : []
                candidates.append(item)
            }
        }

        evaluate(appRecords)
        if includeUserItems {
            evaluate(userRecords)
        }

        candidates.sort { lhs, rhs in
            if lhs.matchScore != rhs.matchScore {
                return lhs.matchScore > rhs.matchScore
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        if let limit, limit >= 0, candidates.count > limit {
            return Array(candidates.prefix(limit))
        }
        return candidates
    }

    private static func emptyQueryScore(for entry: IndexedEntry) -> Double {
        switch entry.kind {
        case .app:
            if entry.path.hasPrefix("/System/") {
                return 200
            }
            return 300
        case .folder:
            return 40
        case .file:
            return 10
        }
    }

    private static func sortEmptyTargets(from records: [SearchRecord], limit: Int?) -> [TargetItem] {
        var targets = records.map(\.baseTarget)
        targets.sort { lhs, rhs in
            if lhs.matchScore != rhs.matchScore {
                return lhs.matchScore > rhs.matchScore
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
        if let limit, limit >= 0, targets.count > limit {
            return Array(targets.prefix(limit))
        }
        return targets
    }

    // MARK: - Private Indexing

    private struct RunningAppInfo: Sendable {
        let url: URL
        let name: String
        let bundleIdentifier: String?
    }

    private func ensureInitialIndex() async {
        let hasIndexed = state.withLock { $0.lastRefreshedAt != nil }
        if !hasIndexed {
            await refreshIndex()
        }
    }

    private static func isExcludedAppBundle(url: URL, excludeCoreServices: Bool) -> Bool {
        let path = url.standardizedFileURL.path
        let stem = url.deletingPathExtension().lastPathComponent
        if stem.contains(" Helper") {
            return true
        }
        if path.contains(".app/") {
            return true
        }
        if excludeCoreServices && path.hasPrefix("/System/Library/CoreServices/") {
            return true
        }
        return false
    }

    private static func captureRunningApps() -> (paths: Set<String>, entries: [RunningAppInfo]) {
        var paths = Set<String>()
        var entries: [RunningAppInfo] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular else { continue }
            guard let bundleURL = app.bundleURL else { continue }
            let standardized = bundleURL.standardizedFileURL
            let path = standardized.path
            guard !path.isEmpty, path.hasSuffix(".app") else { continue }
            guard !isExcludedAppBundle(url: standardized, excludeCoreServices: false) else { continue }

            paths.insert(path)

            let rawName = app.localizedName ?? standardized.deletingPathExtension().lastPathComponent
            if !rawName.isEmpty {
                entries.append(
                    RunningAppInfo(
                        url: standardized,
                        name: rawName,
                        bundleIdentifier: app.bundleIdentifier
                    )
                )
            }
        }

        return (paths, entries)
    }

    private static func scanApplications(
        in directories: [URL],
        runningInfo: (paths: Set<String>, entries: [RunningAppInfo])
    ) -> [IndexedEntry] {
        let fileManager = FileManager.default
        var byPath: [String: IndexedEntry] = [:]

        for directory in directories {
            let rootURL = directory.standardizedFileURL
            guard fileManager.fileExists(atPath: rootURL.path) else { continue }
            scanAppDirectory(
                rootURL,
                depth: 0,
                maxDepth: 2,
                fileManager: fileManager,
                runningPaths: runningInfo.paths,
                into: &byPath
            )
        }

        for running in runningInfo.entries {
            let standardized = running.url.standardizedFileURL
            let path = standardized.path
            guard byPath[path] == nil else { continue }
            guard path.hasSuffix(".app"), fileManager.fileExists(atPath: path) else { continue }
            guard !isExcludedAppBundle(url: standardized, excludeCoreServices: false) else { continue }

            byPath[path] = makeAppEntry(
                url: standardized,
                displayNameOverride: running.name,
                bundleIdentifierOverride: running.bundleIdentifier,
                isRunning: true
            )
        }

        let deduplicated = deduplicateApps(Array(byPath.values))
        return deduplicated.sorted { lhs, rhs in
            let lhsScore = emptyQueryScore(for: lhs)
            let rhsScore = emptyQueryScore(for: rhs)
            if lhsScore != rhsScore {
                return lhsScore > rhsScore
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Deduplicates identical display names when `bundleIdentifier` matches or both bundles live
    /// in the same directory, keeping the primary entry.
    private static func deduplicateApps(_ apps: [IndexedEntry]) -> [IndexedEntry] {
        func prefers(_ candidate: IndexedEntry, over existing: IndexedEntry) -> Bool {
            if candidate.isRunning != existing.isRunning {
                return candidate.isRunning && !existing.isRunning
            }
            let candStem = candidate.url.deletingPathExtension().lastPathComponent
            let existStem = existing.url.deletingPathExtension().lastPathComponent
            let candExactStem = candStem.caseInsensitiveCompare(candidate.name) == .orderedSame
            let existExactStem = existStem.caseInsensitiveCompare(existing.name) == .orderedSame
            if candExactStem != existExactStem {
                return candExactStem && !existExactStem
            }
            if candidate.path.count != existing.path.count {
                return candidate.path.count < existing.path.count
            }
            return candidate.path < existing.path
        }

        var winners: [IndexedEntry] = []
        winners.reserveCapacity(apps.count)
        var indexByName: [String: [Int]] = [:]
        var indexByBundleID: [String: Int] = [:]

        for app in apps {
            let nameKey = app.name.lowercased()
            let parentPath = app.url.deletingLastPathComponent().path
            let bundleID = app.bundleIdentifier?.lowercased()

            var duplicateIndex: Int?
            if let bundleID, !bundleID.isEmpty, let existingIdx = indexByBundleID[bundleID] {
                duplicateIndex = existingIdx
            } else if let indices = indexByName[nameKey] {
                for existingIdx in indices {
                    let existing = winners[existingIdx]
                    if existing.url.deletingLastPathComponent().path == parentPath {
                        duplicateIndex = existingIdx
                        break
                    }
                }
            }

            if let duplicateIndex {
                let existing = winners[duplicateIndex]
                if prefers(app, over: existing) {
                    winners[duplicateIndex] = app
                    if let bundleID, !bundleID.isEmpty {
                        indexByBundleID[bundleID] = duplicateIndex
                    }
                }
            } else {
                let idx = winners.count
                winners.append(app)
                indexByName[nameKey, default: []].append(idx)
                if let bundleID, !bundleID.isEmpty {
                    indexByBundleID[bundleID] = idx
                }
            }
        }

        return winners
    }

    private static func scanAppDirectory(
        _ directory: URL,
        depth: Int,
        maxDepth: Int,
        fileManager: FileManager,
        runningPaths: Set<String>,
        into byPath: inout [String: IndexedEntry]
    ) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        guard let children = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for child in children {
            let standardized = child.standardizedFileURL
            let path = standardized.path
            if standardized.pathExtension.lowercased() == "app" {
                guard !isExcludedAppBundle(url: standardized, excludeCoreServices: true) else { continue }
                guard byPath[path] == nil else { continue }
                let isRunning = runningPaths.contains(path)
                byPath[path] = makeAppEntry(
                    url: standardized,
                    displayNameOverride: nil,
                    bundleIdentifierOverride: nil,
                    isRunning: isRunning
                )
                continue
            }

            guard depth < maxDepth else { continue }
            let values = try? standardized.resourceValues(forKeys: Set(keys))
            guard values?.isDirectory == true, values?.isPackage != true else { continue }

            scanAppDirectory(
                standardized,
                depth: depth + 1,
                maxDepth: maxDepth,
                fileManager: fileManager,
                runningPaths: runningPaths,
                into: &byPath
            )
        }
    }

    private static func makeAppEntry(
        url: URL,
        displayNameOverride: String?,
        bundleIdentifierOverride: String?,
        isRunning: Bool
    ) -> IndexedEntry {
        let path = url.path
        let fileStem = url.deletingPathExtension().lastPathComponent
        let infoPlistURL = url.appendingPathComponent("Contents/Info.plist")
        let infoDict = NSDictionary(contentsOf: infoPlistURL) as? [String: Any]
        let plistName = (infoDict?["CFBundleDisplayName"] as? String)
            ?? (infoDict?["CFBundleName"] as? String)
        let localizedName = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName)
            .map { name -> String in
                name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
            }
        let displayName = [displayNameOverride, plistName, localizedName, fileStem]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? fileStem

        let bundleID = bundleIdentifierOverride ?? (infoDict?["CFBundleIdentifier"] as? String)
        var aliases: [String] = []
        if fileStem.caseInsensitiveCompare(displayName) != .orderedSame {
            aliases.append(fileStem)
        }
        if let bundleID, !bundleID.isEmpty {
            aliases.append(bundleID)
            if let lastComponent = bundleID.split(separator: ".").last {
                aliases.append(String(lastComponent))
            }
        }
        let initials = makeInitials(from: displayName)
        if initials.count >= 2 {
            aliases.append(initials)
        }

        return IndexedEntry(
            id: "app:\(path)",
            name: displayName,
            path: path,
            url: url,
            kind: .app,
            subtitle: abbreviateHomePath(url.deletingLastPathComponent().path),
            kindHint: isRunning ? "Running" : "App",
            aliases: aliases,
            bundleIdentifier: bundleID,
            isRunning: isRunning
        )
    }

    private static func scanUserItems(
        in directories: [URL],
        maxPerDirectory: Int
    ) -> [IndexedEntry] {
        guard maxPerDirectory > 0 else { return [] }
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        var seenPaths = Set<String>()
        var items: [IndexedEntry] = []

        for directory in directories {
            let rootURL = directory.standardizedFileURL
            guard fileManager.fileExists(atPath: rootURL.path) else { continue }
            guard let children = try? fileManager.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            let rootName = rootURL.lastPathComponent
            var count = 0
            for child in children {
                guard count < maxPerDirectory else { break }
                let standardized = child.standardizedFileURL
                let path = standardized.path
                guard seenPaths.insert(path).inserted else { continue }

                let values = try? standardized.resourceValues(forKeys: Set(keys))
                let isDir = values?.isDirectory == true
                let isPackage = values?.isPackage == true
                let ext = standardized.pathExtension.lowercased()

                let kind: IndexedEntry.Kind
                let kindHint: String
                if ext == "app" {
                    kind = .app
                    kindHint = "App"
                } else if isDir && !isPackage {
                    kind = .folder
                    kindHint = "Folder"
                } else {
                    kind = .file
                    kindHint = ext.isEmpty ? "File" : ext.uppercased()
                }

                let name = kind == .app
                    ? standardized.deletingPathExtension().lastPathComponent
                    : standardized.lastPathComponent

                items.append(
                    IndexedEntry(
                        id: "\(kind.rawValue):\(path)",
                        name: name,
                        path: path,
                        url: standardized,
                        kind: kind,
                        subtitle: rootName,
                        kindHint: kindHint
                    )
                )
                count += 1
            }
        }

        return items.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private static func makeInitials(from title: String) -> String {
        let words = title.split { !$0.isLetter && !$0.isNumber }
        return words.compactMap(\.first).map(String.init).joined().lowercased()
    }

    private static func abbreviateHomePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
