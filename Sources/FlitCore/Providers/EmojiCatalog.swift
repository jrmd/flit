import Foundation
import os

/// Thread-safe, curated emoji catalog and recents tracker conforming to `ActionProvider`.
///
/// Provides 600+ distinct emojis across every `EmojiCategory` with descriptive names,
/// shortcodes, and searchable keywords, plus optional JSON persistence for recent emojis.
public final class EmojiCatalog: ActionProvider, Sendable {
    public static let actionID = "emoji"
    public static let defaultMaxRecents = 48

    private struct IndexedEntry: Sendable {
        let payload: EmojiPayload
        let baseTarget: TargetItem
        let titleEntry: PreparedSearchEntry
        let aliasEntries: [PreparedSearchEntry]
        let categoryEntry: PreparedSearchEntry
        let shortcodeLower: String?
    }

    private struct Storage: Sendable {
        var recentCharacters: [String] = []
        var loaded: Bool = false
    }

    public let id: String = "EmojiCatalog"
    public let recentsFileURL: URL?
    public let maxRecents: Int
    public let autoSave: Bool

    private let entries: [EmojiPayload]
    private let indexedEntries: [IndexedEntry]
    private let indexedByCharacter: [String: IndexedEntry]
    private let indexedByCategory: [EmojiCategory: [IndexedEntry]]
    private let entriesByCharacter: [String: EmojiPayload]
    private let entriesByCategory: [EmojiCategory: [EmojiPayload]]
    private let storage: OSAllocatedUnfairLock<Storage>

    public static func defaultRecentsFileURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Flit", isDirectory: true)
            .appendingPathComponent("emoji-recents.json", isDirectory: false)
    }

    public init(
        recentsFileURL: URL? = EmojiCatalog.defaultRecentsFileURL(),
        maxRecents: Int = EmojiCatalog.defaultMaxRecents,
        autoSave: Bool = true,
        entries: [EmojiPayload]? = nil
    ) {
        let source = entries ?? Self.builtInEntries
        var deduped: [EmojiPayload] = []
        deduped.reserveCapacity(source.count)
        var indexed: [IndexedEntry] = []
        indexed.reserveCapacity(source.count)
        var indexedByChar: [String: IndexedEntry] = [:]
        var indexedByCat: [EmojiCategory: [IndexedEntry]] = [:]
        var byChar: [String: EmojiPayload] = [:]
        var byCategory: [EmojiCategory: [EmojiPayload]] = [:]
        var categoryEntryCache: [EmojiCategory: PreparedSearchEntry] = [:]

        for entry in source {
            guard byChar[entry.character] == nil else { continue }
            var aliasStrings = entry.keywords
            if let shortcode = entry.shortcode {
                aliasStrings.insert(shortcode, at: 0)
            }
            let catEntry = categoryEntryCache[entry.category] ?? {
                let created = PreparedSearchEntry(entry.category.displayName)
                categoryEntryCache[entry.category] = created
                return created
            }()
            let baseTarget = TargetItem(
                id: "emoji:\(entry.character)",
                title: entry.name,
                subtitle: entry.shortcode.map { ":\($0):" },
                kindHint: entry.category.displayName,
                icon: .emoji(entry.character),
                payload: .emoji(entry),
                matchScore: 0,
                matchedRanges: []
            )
            let record = IndexedEntry(
                payload: entry,
                baseTarget: baseTarget,
                titleEntry: PreparedSearchEntry(entry.name),
                aliasEntries: aliasStrings.map { PreparedSearchEntry($0) },
                categoryEntry: catEntry,
                shortcodeLower: entry.shortcode?.lowercased()
            )
            deduped.append(entry)
            indexed.append(record)
            indexedByChar[entry.character] = record
            indexedByCat[entry.category, default: []].append(record)
            byChar[entry.character] = entry
            byCategory[entry.category, default: []].append(entry)
        }

        self.entries = deduped
        self.indexedEntries = indexed
        self.indexedByCharacter = indexedByChar
        self.indexedByCategory = indexedByCat
        self.entriesByCharacter = byChar
        self.entriesByCategory = byCategory
        self.recentsFileURL = recentsFileURL
        self.maxRecents = max(1, maxRecents)
        self.autoSave = autoSave
        self.storage = OSAllocatedUnfairLock(initialState: Storage())

        loadRecentsIfNeeded(force: false)
    }

    // MARK: - Catalog Access

    public var count: Int { entries.count }

    public func allEntries() -> [EmojiPayload] {
        entries
    }

    public func entries(in category: EmojiCategory) -> [EmojiPayload] {
        switch category {
        case .all:
            return entries
        case .recent:
            return recentEntries()
        default:
            return entriesByCategory[category] ?? []
        }
    }

    public func entry(for character: String) -> EmojiPayload? {
        entriesByCharacter[character]
    }

    // MARK: - Recents Tracking

    public func recentEntries() -> [EmojiPayload] {
        loadRecentsIfNeeded(force: false)
        let chars = storage.withLock { $0.recentCharacters }
        return chars.compactMap { entriesByCharacter[$0] }
    }

    public func recentCharacters() -> [String] {
        loadRecentsIfNeeded(force: false)
        return storage.withLock { $0.recentCharacters }
    }

    public func recordRecent(_ character: String) {
        guard entriesByCharacter[character] != nil else { return }
        loadRecentsIfNeeded(force: false)
        let snapshot = storage.withLock { state -> [String] in
            state.recentCharacters.removeAll { $0 == character }
            state.recentCharacters.insert(character, at: 0)
            if state.recentCharacters.count > maxRecents {
                state.recentCharacters = Array(state.recentCharacters.prefix(maxRecents))
            }
            return state.recentCharacters
        }
        if autoSave {
            saveRecents(snapshot)
        }
    }

    public func clearRecents() {
        let snapshot = storage.withLock { state -> [String] in
            state.recentCharacters = []
            state.loaded = true
            return []
        }
        if autoSave {
            saveRecents(snapshot)
        }
    }

    public func loadRecents(force: Bool = false) {
        loadRecentsIfNeeded(force: force)
    }

    public func flushRecents() {
        let snapshot = storage.withLock { $0.recentCharacters }
        saveRecents(snapshot)
    }

    // MARK: - Search

    /// Searches the emoji catalog using pre-indexed `PreparedSearchEntry` fields and
    /// `FuzzyMatcher.matchBest(preparedQuery:...)` for sub-millisecond filtering.
    /// When `query` is empty, recent emojis are returned first followed by the remaining catalog.
    public func search(
        query: String,
        category: EmojiCategory = .all,
        limit: Int = 200
    ) -> [TargetItem] {
        let effectiveLimit = max(0, limit)
        guard effectiveLimit > 0 else { return [] }

        let recentChars = recentCharacters()
        let candidates: [IndexedEntry]
        switch category {
        case .all:
            candidates = indexedEntries
        case .recent:
            candidates = recentChars.compactMap { indexedByCharacter[$0] }
        default:
            candidates = indexedByCategory[category] ?? []
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if category == .all, !recentChars.isEmpty {
                let recents = recentChars.compactMap { indexedByCharacter[$0] }
                let recentSet = Set(recentChars)
                let rest = candidates.filter { !recentSet.contains($0.payload.character) }
                return (recents + rest).prefix(effectiveLimit).map(\.baseTarget)
            }
            return candidates.prefix(effectiveLimit).map(\.baseTarget)
        }

        let normalizedQuery = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        let searchString = normalizedQuery.isEmpty ? trimmed : normalizedQuery
        let searchLower = searchString.lowercased()
        let preparedQuery = FuzzyMatcher.prepareQuery(searchString)
        let recentOrder: [String: Int] = Dictionary(
            uniqueKeysWithValues: recentChars.enumerated().map { ($1, $0) }
        )

        var matches: [(indexed: IndexedEntry, score: Double, ranges: [MatchedRange])] = []
        matches.reserveCapacity(min(candidates.count, 128))

        for candidate in candidates {
            if candidate.payload.character == trimmed {
                matches.append((candidate, 2_000, []))
                continue
            }

            guard let best = FuzzyMatcher.matchBest(
                preparedQuery: preparedQuery,
                title: candidate.titleEntry,
                aliases: candidate.aliasEntries,
                subtitle: candidate.categoryEntry
            ) else {
                continue
            }

            var score = best.result.score
            if let recentRank = recentOrder[candidate.payload.character] {
                score += max(0, 60.0 - Double(recentRank) * 2.0)
            }
            if let shortcodeLower = candidate.shortcodeLower, shortcodeLower == searchLower {
                score += 120
            }

            matches.append((
                indexed: candidate,
                score: score,
                ranges: best.matchedTitle ? best.result.matchedRanges : []
            ))
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.indexed.payload.name.localizedCaseInsensitiveCompare(rhs.indexed.payload.name) == .orderedAscending
        }

        return matches.prefix(effectiveLimit).map { match in
            var item = match.indexed.baseTarget
            item.matchScore = match.score
            item.matchedRanges = match.ranges
            return item
        }
    }

    // MARK: - ActionProvider

    public func actions() -> [FlitAction] {
        [
            FlitAction(
                id: Self.actionID,
                title: "Emoji",
                aliases: ["emojis", "em", "symbol", "kaomoji"],
                subtitle: "Search and paste emojis",
                kind: .emoji,
                icon: .sfSymbol(name: "face.smiling", tintHex: "#F5A623"),
                requiresTarget: true,
                supportsRichPrototype: .emoji,
                placeholder: "Search emojis...",
                providerID: id,
                basePriority: 85
            )
        ]
    }

    public func targetsSync(for action: FlitAction, query: String) -> [TargetItem]? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Return the full catalog when browsing with an empty query so rich EmojiGridView
        // category tabs never miss entries located later in the catalog.
        let limit = trimmed.isEmpty ? entries.count : 200
        return search(query: query, category: .all, limit: limit)
    }

    public func targets(for action: FlitAction, query: String) async -> [TargetItem] {
        targetsSync(for: action, query: query) ?? []
    }

    public func execute(action: FlitAction, target: TargetItem?) async throws -> ExecutionFeedback {
        guard let target else {
            throw FlitActionError.missingTarget(actionTitle: action.title)
        }
        guard case .emoji(let emoji) = target.payload else {
            throw FlitActionError.invalidPayload(expected: "emoji")
        }
        recordRecent(emoji.character)
        // `ActionExecutor` handles hiding, reactivating the frontmost app, and Cmd+V pasting
        // when `autoPasteRichTargets` is enabled.
        return .success("Selected \(emoji.character) \(emoji.name)")
    }

    // MARK: - Private Helpers

    private func loadRecentsIfNeeded(force: Bool) {
        guard let url = recentsFileURL else {
            storage.withLock { $0.loaded = true }
            return
        }
        let alreadyLoaded = storage.withLock { $0.loaded }
        guard force || !alreadyLoaded else { return }

        var decoded: [String] = []
        if let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            var seen = Set<String>()
            for char in list where entriesByCharacter[char] != nil && seen.insert(char).inserted {
                decoded.append(char)
                if decoded.count >= maxRecents { break }
            }
        }

        let finalDecoded = decoded
        storage.withLock { state in
            state.recentCharacters = finalDecoded
            state.loaded = true
        }
    }

    private func saveRecents(_ characters: [String]) {
        guard let url = recentsFileURL else { return }
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(characters)
            try data.write(to: url, options: .atomic)
        } catch {
            // Persistence failures must not break search or selection.
        }
    }

    private static func e(
        _ character: String,
        _ name: String,
        _ shortcode: String,
        _ category: EmojiCategory,
        _ keywords: [String] = []
    ) -> EmojiPayload {
        EmojiPayload(
            character: character,
            name: name,
            keywords: keywords,
            category: category,
            shortcode: shortcode
        )
    }

    // MARK: - Curated Catalog (600+ Distinct Emojis)

    public static let builtInEntries: [EmojiPayload] = {
        var list: [EmojiPayload] = []
        list.reserveCapacity(720)
        list.append(contentsOf: smileyEntries)
        list.append(contentsOf: peopleEntries)
        list.append(contentsOf: animalEntries)
        list.append(contentsOf: foodEntries)
        list.append(contentsOf: travelEntries)
        list.append(contentsOf: activityEntries)
        list.append(contentsOf: objectEntries)
        list.append(contentsOf: symbolEntries)
        list.append(contentsOf: flagEntries)
        return list
    }()

    private static let smileyEntries: [EmojiPayload] = [
        e("😀", "Grinning Face", "grinning", .smileys, ["smile", "happy", "joy", "cheerful"]),
        e("😃", "Grinning Face with Big Eyes", "smiley", .smileys, ["smile", "happy", "glad"]),
        e("😄", "Grinning Face with Smiling Eyes", "smile", .smileys, ["happy", "laugh", "joy"]),
        e("😁", "Beaming Face with Smiling Eyes", "grin", .smileys, ["smile", "teeth", "happy"]),
        e("😆", "Grinning Squinting Face", "laughing", .smileys, ["lol", "haha", "satisfied"]),
        e("😅", "Grinning Face with Sweat", "sweat_smile", .smileys, ["phew", "relief", "nervous", "awkward"]),
        e("🤣", "Rolling on the Floor Laughing", "rofl", .smileys, ["lmao", "lol", "hilarious", "laugh"]),
        e("😂", "Face with Tears of Joy", "joy", .smileys, ["laugh", "crying", "lol", "haha", "funny"]),
        e("🙂", "Slightly Smiling Face", "slightly_smiling_face", .smileys, ["smile", "ok", "fine"]),
        e("🙃", "Upside-Down Face", "upside_down_face", .smileys, ["sarcasm", "silly", "ironic"]),
        e("🫠", "Melting Face", "melting_face", .smileys, ["hot", "embarrassed", "disappear"]),
        e("😉", "Winking Face", "wink", .smileys, ["flirt", "joke", "cheeky"]),
        e("😊", "Smiling Face with Smiling Eyes", "blush", .smileys, ["happy", "warm", "shy", "proud"]),
        e("😇", "Smiling Face with Halo", "innocent", .smileys, ["angel", "good", "blessed"]),
        e("🥰", "Smiling Face with Hearts", "smiling_face_with_three_hearts", .smileys, ["love", "adore", "crush", "warm"]),
        e("😍", "Smiling Face with Heart-Eyes", "heart_eyes", .smileys, ["love", "crush", "infatuation", "obsessed"]),
        e("🤩", "Star-Struck", "star_struck", .smileys, ["wow", "amazing", "excited", "fan"]),
        e("😘", "Face Blowing a Kiss", "kissing_heart", .smileys, ["love", "kiss", "flirt", "thanks"]),
        e("😗", "Kissing Face", "kissing", .smileys, ["kiss", "smooch"]),
        e("😚", "Kissing Face with Closed Eyes", "kissing_closed_eyes", .smileys, ["kiss", "blush", "love"]),
        e("😙", "Kissing Face with Smiling Eyes", "kissing_smiling_eyes", .smileys, ["kiss", "happy"]),
        e("🥲", "Smiling Face with Tear", "smiling_face_with_tear", .smileys, ["proud", "touched", "bittersweet", "grateful"]),
        e("😋", "Face Savoring Food", "yum", .smileys, ["delicious", "tasty", "yummy"]),
        e("😛", "Face with Tongue", "stuck_out_tongue", .smileys, ["silly", "playful", "joke"]),
        e("😜", "Winking Face with Tongue", "stuck_out_tongue_winking_eye", .smileys, ["crazy", "goofy", "playful"]),
        e("🤪", "Zany Face", "zany_face", .smileys, ["wild", "crazy", "goofy", "silly"]),
        e("😝", "Squinting Face with Tongue", "stuck_out_tongue_closed_eyes", .smileys, ["yuck", "playful", "prank"]),
        e("🤑", "Money-Mouth Face", "money_mouth_face", .smileys, ["rich", "cash", "dollar", "profit"]),
        e("🤗", "Smiling Face with Open Hands", "hugs", .smileys, ["hug", "warm", "welcome", "care"]),
        e("🤭", "Face with Hand Over Mouth", "hand_over_mouth", .smileys, ["oops", "giggle", "whoops", "secret"]),
        e("🫢", "Face with Open Eyes and Hand Over Mouth", "face_with_open_eyes_and_hand_over_mouth", .smileys, ["gasp", "shock", "omg"]),
        e("🫣", "Face with Peeking Eye", "face_with_peeking_eye", .smileys, ["shy", "nervous", "peek", "scared"]),
        e("🤫", "Shushing Face", "shushing_face", .smileys, ["quiet", "shh", "secret", "silence"]),
        e("🤔", "Thinking Face", "thinking", .smileys, ["hmm", "wonder", "consider", "curious"]),
        e("🫡", "Saluting Face", "saluting_face", .smileys, ["yes", "respect", "roger", "aye"]),
        e("🤐", "Zipper-Mouth Face", "zipper_mouth_face", .smileys, ["quiet", "secret", "mute", "sealed"]),
        e("🤨", "Face with Raised Eyebrow", "raised_eyebrow", .smileys, ["skeptical", "suspicious", "really", "doubt"]),
        e("😐", "Neutral Face", "neutral_face", .smileys, ["meh", "blank", "deadpan"]),
        e("😑", "Expressionless Face", "expressionless", .smileys, ["blank", "unimpressed", "done"]),
        e("😶", "Face Without Mouth", "no_mouth", .smileys, ["speechless", "silent", "quiet"]),
        e("🫥", "Dotted Line Face", "dotted_line_face", .smileys, ["invisible", "hide", "introvert"]),
        e("😏", "Smirking Face", "smirk", .smileys, ["smug", "sly", "cheeky"]),
        e("😒", "Unamused Face", "unamused", .smileys, ["annoyed", "bored", "meh", "sigh"]),
        e("🙄", "Face with Rolling Eyes", "roll_eyes", .smileys, ["eyeroll", "annoyed", "whatever"]),
        e("😬", "Grimacing Face", "grimacing", .smileys, ["awkward", "yikes", "cringe", "oops"]),
        e("😮‍💨", "Face Exhaling", "face_exhaling", .smileys, ["sigh", "relief", "tired", "phew"]),
        e("🤥", "Lying Face", "lying_face", .smileys, ["pinocchio", "lie", "fib"]),
        e("😌", "Relieved Face", "relieved", .smileys, ["calm", "peace", "zen", "content"]),
        e("😔", "Pensive Face", "pensive", .smileys, ["sad", "thoughtful", "down", "sorry"]),
        e("😪", "Sleepy Face", "sleepy", .smileys, ["tired", "sleep", "nap"]),
        e("🤤", "Drooling Face", "drooling_face", .smileys, ["hungry", "want", "yummy"]),
        e("😴", "Sleeping Face", "sleeping", .smileys, ["zzz", "sleep", "nap", "tired"]),
        e("😷", "Face with Medical Mask", "mask", .smileys, ["sick", "covid", "health", "doctor"]),
        e("🤒", "Face with Thermometer", "face_with_thermometer", .smileys, ["sick", "fever", "ill"]),
        e("🤕", "Face with Head-Bandage", "face_with_head_bandage", .smileys, ["hurt", "injured", "ouch"]),
        e("🤢", "Nauseated Face", "nauseated_face", .smileys, ["sick", "gross", "ill"]),
        e("🤮", "Face Vomiting", "vomiting_face", .smileys, ["puke", "gross", "sick"]),
        e("🤧", "Sneezing Face", "sneezing_face", .smileys, ["achoo", "cold", "allergy"]),
        e("🥵", "Hot Face", "hot_face", .smileys, ["heat", "sweat", "summer", "spicy"]),
        e("🥶", "Cold Face", "cold_face", .smileys, ["freezing", "winter", "ice", "brr"]),
        e("🥴", "Woozy Face", "woozy_face", .smileys, ["dizzy", "drunk", "tipsy"]),
        e("😵", "Face with Crossed-Out Eyes", "dizzy_face", .smileys, ["dead", "knocked out", "shock"]),
        e("😵‍💫", "Face with Spiral Eyes", "face_with_spiral_eyes", .smileys, ["dizzy", "confused", "hypnotized"]),
        e("🤯", "Exploding Head", "exploding_head", .smileys, ["mind blown", "shock", "wow", "boom"]),
        e("🤠", "Cowboy Hat Face", "cowboy_hat_face", .smileys, ["yeehaw", "western", "howdy"]),
        e("🥳", "Partying Face", "partying_face", .smileys, ["party", "celebrate", "birthday", "congrats"]),
        e("🥸", "Disguised Face", "disguised_face", .smileys, ["glasses", "mustache", "incognito"]),
        e("😎", "Smiling Face with Sunglasses", "sunglasses", .smileys, ["cool", "chill", "awesome", "boss"]),
        e("🤓", "Nerd Face", "nerd_face", .smileys, ["geek", "glasses", "smart", "code"]),
        e("🧐", "Face with Monocle", "monocle_face", .smileys, ["inspect", "curious", "fancy", "debug"]),
        e("😕", "Confused Face", "confused", .smileys, ["puzzled", "unsure", "huh"]),
        e("🫤", "Face with Diagonal Mouth", "face_with_diagonal_mouth", .smileys, ["skeptical", "meh", "unsure"]),
        e("😟", "Worried Face", "worried", .smileys, ["concerned", "anxious", "nervous"]),
        e("🙁", "Slightly Frowning Face", "slightly_frowning_face", .smileys, ["sad", "bummer", "disappointed"]),
        e("☹️", "Frowning Face", "frowning_face", .smileys, ["sad", "unhappy"]),
        e("😮", "Face with Open Mouth", "open_mouth", .smileys, ["wow", "oh", "surprise"]),
        e("😯", "Hushed Face", "hushed", .smileys, ["quiet", "surprise", "shock"]),
        e("😲", "Astonished Face", "astonished", .smileys, ["shocked", "amazed", "wow", "gasp"]),
        e("😳", "Flushed Face", "flushed", .smileys, ["embarrassed", "shy", "blush", "oops"]),
        e("🥺", "Pleading Face", "pleading_face", .smileys, ["puppy eyes", "please", "cute", "sad"]),
        e("🥹", "Face Holding Back Tears", "face_holding_back_tears", .smileys, ["moved", "emotional", "grateful", "aww"]),
        e("😦", "Frowning Face with Open Mouth", "frowning", .smileys, ["gasp", "oh no"]),
        e("😧", "Anguished Face", "anguished", .smileys, ["stunned", "upset", "pain"]),
        e("😨", "Fearful Face", "fearful", .smileys, ["scared", "afraid", "fear"]),
        e("😰", "Anxious Face with Sweat", "cold_sweat", .smileys, ["nervous", "stress", "panic"]),
        e("😥", "Sad but Relieved Face", "disappointed_relieved", .smileys, ["phew", "close call"]),
        e("😢", "Crying Face", "cry", .smileys, ["sad", "tear", "upset"]),
        e("😭", "Loudly Crying Face", "sob", .smileys, ["crying", "sad", "bawl", "dramatic"]),
        e("😱", "Face Screaming in Fear", "scream", .smileys, ["omg", "shock", "horror", "scared"]),
        e("😖", "Confounded Face", "confounded", .smileys, ["frustrated", "ugh"]),
        e("😣", "Persevering Face", "persevere", .smileys, ["struggle", "effort", "ouch"]),
        e("😞", "Disappointed Face", "disappointed", .smileys, ["sad", "letdown", "sorry"]),
        e("😓", "Downcast Face with Sweat", "sweat", .smileys, ["tired", "hard work", "stress"]),
        e("😩", "Weary Face", "weary", .smileys, ["tired", "exhausted", "ugh"]),
        e("😫", "Tired Face", "tired_face", .smileys, ["exhausted", "frustrated"]),
        e("🥱", "Yawning Face", "yawning_face", .smileys, ["bored", "sleepy", "tired"]),
        e("😤", "Face with Steam From Nose", "triumph", .smileys, ["angry", "proud", "determined"]),
        e("😡", "Enraged Face", "rage", .smileys, ["angry", "mad", "furious"]),
        e("😠", "Angry Face", "angry", .smileys, ["mad", "annoyed", "grumpy"]),
        e("🤬", "Face with Symbols on Mouth", "cursing_face", .smileys, ["swear", "angry", "rant"]),
        e("😈", "Smiling Face with Horns", "smiling_imp", .smileys, ["devil", "mischief", "evil"]),
        e("👿", "Angry Face with Horns", "imp", .smileys, ["devil", "angry", "evil"]),
        e("💀", "Skull", "skull", .smileys, ["dead", "rip", "spooky", "lol"]),
        e("☠️", "Skull and Crossbones", "skull_and_crossbones", .smileys, ["danger", "pirate", "poison"]),
        e("💩", "Pile of Poo", "poop", .smileys, ["shit", "crap", "funny", "turd"]),
        e("🤡", "Clown Face", "clown_face", .smileys, ["circus", "silly", "joke"]),
        e("👹", "Ogre", "japanese_ogre", .smileys, ["monster", "oni", "mask"]),
        e("👺", "Goblin", "japanese_goblin", .smileys, ["tengu", "mask"]),
        e("👻", "Ghost", "ghost", .smileys, ["boo", "spooky", "halloween", "snap"]),
        e("👽", "Alien", "alien", .smileys, ["ufo", "space", "et"]),
        e("👾", "Alien Monster", "space_invader", .smileys, ["game", "retro", "pixel", "arcade"]),
        e("🤖", "Robot", "robot", .smileys, ["ai", "bot", "tech", "automation"]),
        e("😺", "Grinning Cat", "smiley_cat", .smileys, ["cat", "smile", "happy"]),
        e("😸", "Grinning Cat with Smiling Eyes", "smile_cat", .smileys, ["cat", "happy"]),
        e("😹", "Cat with Tears of Joy", "joy_cat", .smileys, ["cat", "laugh"]),
        e("😻", "Smiling Cat with Heart-Eyes", "heart_eyes_cat", .smileys, ["cat", "love"]),
        e("😼", "Cat with Wry Smile", "smirk_cat", .smileys, ["cat", "smirk"]),
        e("🙈", "See-No-Evil Monkey", "see_no_evil", .smileys, ["monkey", "oops", "shy", "hide"]),
        e("🙉", "Hear-No-Evil Monkey", "hear_no_evil", .smileys, ["monkey", "ignore"]),
        e("🙊", "Speak-No-Evil Monkey", "speak_no_evil", .smileys, ["monkey", "secret", "oops"]),
    ]

    private static let peopleEntries: [EmojiPayload] = [
        e("👋", "Waving Hand", "wave", .people, ["hello", "hi", "bye", "hey"]),
        e("🤚", "Raised Back of Hand", "raised_back_of_hand", .people, ["hand", "stop"]),
        e("🖐️", "Hand with Fingers Splayed", "hand_splayed", .people, ["five", "stop", "hi"]),
        e("✋", "Raised Hand", "raised_hand", .people, ["stop", "high five", "volunteer"]),
        e("🖖", "Vulcan Salute", "vulcan_salute", .people, ["spock", "star trek", "live long"]),
        e("🫱", "Rightwards Hand", "rightwards_hand", .people, ["offer", "handshake"]),
        e("🫲", "Leftwards Hand", "leftwards_hand", .people, ["receive", "handshake"]),
        e("👌", "OK Hand", "ok_hand", .people, ["perfect", "good", "nice", "yes"]),
        e("🤌", "Pinched Fingers", "pinched_fingers", .people, ["italian", "chef kiss", "what"]),
        e("🤏", "Pinching Hand", "pinching_hand", .people, ["small", "tiny", "little bit"]),
        e("✌️", "Victory Hand", "v", .people, ["peace", "two", "win"]),
        e("🤞", "Crossed Fingers", "crossed_fingers", .people, ["luck", "hope", "wish"]),
        e("🫰", "Hand with Index Finger and Thumb Crossed", "hand_with_index_finger_and_thumb_crossed", .people, ["finger heart", "love", "money"]),
        e("🤟", "Love-You Gesture", "love_you_gesture", .people, ["ily", "love", "rock"]),
        e("🤘", "Sign of the Horns", "metal", .people, ["rock", "concert", "awesome"]),
        e("🤙", "Call Me Hand", "call_me_hand", .people, ["shaka", "phone", "chill", "hang loose"]),
        e("👈", "Backhand Index Pointing Left", "point_left", .people, ["left", "direction"]),
        e("👉", "Backhand Index Pointing Right", "point_right", .people, ["right", "direction", "next"]),
        e("👆", "Backhand Index Pointing Up", "point_up_2", .people, ["up", "above"]),
        e("🖕", "Middle Finger", "middle_finger", .people, ["rude"]),
        e("👇", "Backhand Index Pointing Down", "point_down", .people, ["down", "below"]),
        e("☝️", "Index Pointing Up", "point_up", .people, ["one", "idea", "wait"]),
        e("🫵", "Index Pointing at the Viewer", "index_pointing_at_the_viewer", .people, ["you", "point"]),
        e("👍", "Thumbs Up", "thumbsup", .people, ["+1", "yes", "approve", "good", "like", "ok", "lgtm"]),
        e("👎", "Thumbs Down", "thumbsdown", .people, ["-1", "no", "dislike", "bad"]),
        e("✊", "Raised Fist", "fist", .people, ["power", "solidarity", "punch"]),
        e("👊", "Oncoming Fist", "facepunch", .people, ["fist bump", "bro", "punch"]),
        e("🤛", "Left-Facing Fist", "fist_left", .people, ["bump", "fist"]),
        e("🤜", "Right-Facing Fist", "fist_right", .people, ["bump", "fist"]),
        e("👏", "Clapping Hands", "clap", .people, ["applause", "bravo", "congrats", "praise"]),
        e("🙌", "Raising Hands", "raised_hands", .people, ["yay", "hooray", "praise", "celebrate"]),
        e("🫶", "Heart Hands", "heart_hands", .people, ["love", "support", "appreciate"]),
        e("👐", "Open Hands", "open_hands", .people, ["hug", "jazz hands"]),
        e("🤲", "Palms Up Together", "palms_up_together", .people, ["pray", "offer", "cup"]),
        e("🤝", "Handshake", "handshake", .people, ["deal", "agree", "meeting", "partner"]),
        e("🙏", "Folded Hands", "pray", .people, ["please", "thanks", "thank you", "grateful", "namaste"]),
        e("✍️", "Writing Hand", "writing_hand", .people, ["write", "note", "sign", "author"]),
        e("💅", "Nail Polish", "nail_care", .people, ["beauty", "sassy", "fabulous"]),
        e("🤳", "Selfie", "selfie", .people, ["camera", "phone", "photo"]),
        e("💪", "Flexed Biceps", "muscle", .people, ["strong", "gym", "workout", "power"]),
        e("🦾", "Mechanical Arm", "mechanical_arm", .people, ["robot", "prosthetic", "cyber"]),
        e("👀", "Eyes", "eyes", .people, ["look", "see", "watch", "review", "lgtm", "curious"]),
        e("👁️", "Eye", "eye", .people, ["see", "vision", "watch"]),
        e("👂", "Ear", "ear", .people, ["listen", "hear", "sound"]),
        e("👃", "Nose", "nose", .people, ["smell", "sniff"]),
        e("🧠", "Brain", "brain", .people, ["smart", "think", "mind", "ai", "idea"]),
        e("🫀", "Anatomical Heart", "anatomical_heart", .people, ["health", "pulse", "organ"]),
        e("🫁", "Lungs", "lungs", .people, ["breathe", "health"]),
        e("🦷", "Tooth", "tooth", .people, ["dentist", "smile"]),
        e("🦴", "Bone", "bone", .people, ["skeleton", "dog"]),
        e("👣", "Footprints", "footprints", .people, ["walk", "steps", "trail"]),
        e("👤", "Bust in Silhouette", "bust_in_silhouette", .people, ["user", "person", "profile", "account"]),
        e("👥", "Busts in Silhouette", "busts_in_silhouette", .people, ["users", "team", "group", "people"]),
        e("🫂", "People Hugging", "people_hugging", .people, ["hug", "comfort", "love", "care"]),
        e("👶", "Baby", "baby", .people, ["child", "infant", "kid"]),
        e("🧒", "Child", "child", .people, ["kid", "young"]),
        e("👦", "Boy", "boy", .people, ["kid", "male"]),
        e("👧", "Girl", "girl", .people, ["kid", "female"]),
        e("🧑", "Person", "person", .people, ["adult", "human"]),
        e("👨", "Man", "man", .people, ["guy", "adult"]),
        e("👩", "Woman", "woman", .people, ["lady", "adult"]),
        e("🧓", "Older Person", "older_adult", .people, ["senior", "elder"]),
        e("👨‍💻", "Man Technologist", "man_technologist", .people, ["developer", "coder", "engineer", "dev", "mac"]),
        e("👩‍💻", "Woman Technologist", "woman_technologist", .people, ["developer", "coder", "engineer", "dev", "mac"]),
        e("🧑‍💻", "Technologist", "technologist", .people, ["developer", "programmer", "engineer", "laptop"]),
        e("🧑‍🎨", "Artist", "artist", .people, ["design", "paint", "creative"]),
        e("🧑‍🚀", "Astronaut", "astronaut", .people, ["space", "rocket", "nasa"]),
        e("🧑‍🍳", "Cook", "cook", .people, ["chef", "food", "kitchen"]),
        e("🧑‍⚕️", "Health Worker", "health_worker", .people, ["doctor", "nurse", "medical"]),
        e("🧑‍🏫", "Teacher", "teacher", .people, ["school", "professor", "learn"]),
        e("🕵️", "Detective", "detective", .people, ["investigate", "spy", "debug"]),
        e("🥷", "Ninja", "ninja", .people, ["stealth", "fast", "hidden"]),
        e("🦸", "Superhero", "superhero", .people, ["hero", "cape", "save"]),
        e("🧙", "Mage", "mage", .people, ["wizard", "magic", "spell"]),
        e("🤷", "Person Shrugging", "shrug", .people, ["idk", "whatever", "dunno", "maybe"]),
        e("🤦", "Person Facepalming", "facepalm", .people, ["doh", "ugh", "mistake", "smh"]),
        e("🙆", "Person Gesturing OK", "ok_person", .people, ["yes", "approve"]),
        e("🙅", "Person Gesturing NO", "no_good", .people, ["no", "nope", "stop"]),
        e("🙋", "Person Raising Hand", "raising_hand", .people, ["question", "me", "hi"]),
        e("🙇", "Person Bowing", "bow", .people, ["sorry", "respect", "thanks"]),
        e("🏃", "Person Running", "runner", .people, ["run", "fast", "sprint", "exercise"]),
        e("🚶", "Person Walking", "walking", .people, ["walk", "stroll"]),
        e("🧘", "Person in Lotus Position", "person_in_lotus_position", .people, ["yoga", "meditate", "calm", "zen"]),
        e("💃", "Woman Dancing", "dancer", .people, ["dance", "party", "salsa"]),
        e("🕺", "Man Dancing", "man_dancing", .people, ["dance", "party", "disco"]),
    ]

    private static let animalEntries: [EmojiPayload] = [
        e("🐶", "Dog Face", "dog", .animals, ["puppy", "pet", "cute", "bark"]),
        e("🐱", "Cat Face", "cat", .animals, ["kitten", "pet", "meow", "cute"]),
        e("🐭", "Mouse Face", "mouse", .animals, ["rodent", "small"]),
        e("🐹", "Hamster", "hamster", .animals, ["pet", "cute"]),
        e("🐰", "Rabbit Face", "rabbit", .animals, ["bunny", "easter", "cute"]),
        e("🦊", "Fox", "fox_face", .animals, ["clever", "orange", "animal"]),
        e("🐻", "Bear", "bear", .animals, ["grizzly", "woods", "cute"]),
        e("🐼", "Panda", "panda_face", .animals, ["bamboo", "cute", "china"]),
        e("🐻‍❄️", "Polar Bear", "polar_bear", .animals, ["arctic", "white", "cold"]),
        e("🐨", "Koala", "koala", .animals, ["australia", "cute"]),
        e("🐯", "Tiger Face", "tiger", .animals, ["cat", "stripes", "wild"]),
        e("🦁", "Lion", "lion", .animals, ["king", "roar", "wild"]),
        e("🐮", "Cow Face", "cow", .animals, ["moo", "farm", "milk"]),
        e("🐷", "Pig Face", "pig", .animals, ["oink", "farm"]),
        e("🐸", "Frog", "frog", .animals, ["toad", "green", "ribbit"]),
        e("🐵", "Monkey Face", "monkey_face", .animals, ["ape", "banana"]),
        e("🐔", "Chicken", "chicken", .animals, ["bird", "farm", "cluck"]),
        e("🐧", "Penguin", "penguin", .animals, ["linux", "bird", "cold", "ice"]),
        e("🐦", "Bird", "bird", .animals, ["tweet", "fly"]),
        e("🐤", "Baby Chick", "baby_chick", .animals, ["bird", "cute", "easter"]),
        e("🦆", "Duck", "duck", .animals, ["quack", "rubber duck", "debug"]),
        e("🦅", "Eagle", "eagle", .animals, ["bird", "fly", "freedom"]),
        e("🦉", "Owl", "owl", .animals, ["night", "wise", "bird"]),
        e("🦇", "Bat", "bat", .animals, ["halloween", "night", "vampire"]),
        e("🐺", "Wolf", "wolf", .animals, ["pack", "howl", "wild"]),
        e("🐗", "Boar", "boar", .animals, ["pig", "wild"]),
        e("🐴", "Horse Face", "horse", .animals, ["pony", "ride"]),
        e("🦄", "Unicorn", "unicorn", .animals, ["magic", "startup", "rainbow", "myth"]),
        e("🐝", "Honeybee", "bee", .animals, ["honey", "buzz", "insect"]),
        e("🪱", "Worm", "worm", .animals, ["soil", "bug"]),
        e("🐛", "Bug", "bug", .animals, ["insect", "error", "issue", "debug"]),
        e("🦋", "Butterfly", "butterfly", .animals, ["fly", "spring", "pretty"]),
        e("🐌", "Snail", "snail", .animals, ["slow", "shell"]),
        e("🐞", "Lady Beetle", "lady_beetle", .animals, ["ladybug", "bug", "luck"]),
        e("🐜", "Ant", "ant", .animals, ["insect", "small"]),
        e("🦟", "Mosquito", "mosquito", .animals, ["bug", "bite"]),
        e("🕷️", "Spider", "spider", .animals, ["web", "halloween"]),
        e("🦂", "Scorpion", "scorpion", .animals, ["desert", "sting"]),
        e("🐢", "Turtle", "turtle", .animals, ["slow", "shell", "sea"]),
        e("🐍", "Snake", "snake", .animals, ["python", "slither", "reptile"]),
        e("🦎", "Lizard", "lizard", .animals, ["gecko", "reptile"]),
        e("🦖", "T-Rex", "t-rex", .animals, ["dinosaur", "dino", "rawr"]),
        e("🦕", "Sauropod", "sauropod", .animals, ["dinosaur", "dino"]),
        e("🐙", "Octopus", "octopus", .animals, ["sea", "github", "tentacle"]),
        e("🦑", "Squid", "squid", .animals, ["sea", "ocean"]),
        e("🦀", "Crab", "crab", .animals, ["rust", "ferris", "sea", "beach"]),
        e("🦞", "Lobster", "lobster", .animals, ["sea", "seafood"]),
        e("🦐", "Shrimp", "shrimp", .animals, ["prawn", "sea"]),
        e("🐠", "Tropical Fish", "tropical_fish", .animals, ["sea", "swim", "nemo"]),
        e("🐟", "Fish", "fish", .animals, ["sea", "ocean", "swim"]),
        e("🐡", "Blowfish", "blowfish", .animals, ["puffer", "sea"]),
        e("🐬", "Dolphin", "dolphin", .animals, ["sea", "ocean", "smart"]),
        e("🐳", "Spouting Whale", "whale", .animals, ["docker", "ocean", "big"]),
        e("🐋", "Whale", "whale2", .animals, ["ocean", "sea"]),
        e("🦈", "Shark", "shark", .animals, ["jaws", "ocean", "fish"]),
        e("🐊", "Crocodile", "crocodile", .animals, ["alligator", "reptile"]),
        e("🐆", "Leopard", "leopard", .animals, ["spots", "cat"]),
        e("🦓", "Zebra", "zebra", .animals, ["stripes", "safari"]),
        e("🦍", "Gorilla", "gorilla", .animals, ["ape", "strong"]),
        e("🐘", "Elephant", "elephant", .animals, ["postgres", "big", "safari"]),
        e("🦛", "Hippopotamus", "hippopotamus", .animals, ["hippo", "safari"]),
        e("🦏", "Rhinoceros", "rhinoceros", .animals, ["rhino", "safari"]),
        e("🐫", "Two-Hump Camel", "camel", .animals, ["desert", "perl"]),
        e("🦒", "Giraffe", "giraffe", .animals, ["tall", "safari"]),
        e("🦘", "Kangaroo", "kangaroo", .animals, ["australia", "jump"]),
        e("🦙", "Llama", "llama", .animals, ["ai", "alpaca", "fluffy"]),
        e("🦥", "Sloth", "sloth", .animals, ["slow", "lazy", "chill"]),
        e("🦦", "Otter", "otter", .animals, ["cute", "river"]),
        e("🦩", "Flamingo", "flamingo", .animals, ["pink", "bird"]),
        e("🦚", "Peacock", "peacock", .animals, ["bird", "colorful"]),
        e("🦜", "Parrot", "parrot", .animals, ["bird", "talk"]),
        e("🦢", "Swan", "swan", .animals, ["bird", "grace"]),
        e("🌵", "Cactus", "cactus", .animals, ["desert", "plant"]),
        e("🎄", "Christmas Tree", "christmas_tree", .animals, ["holiday", "xmas", "pine"]),
        e("🌲", "Evergreen Tree", "evergreen_tree", .animals, ["forest", "pine", "nature"]),
        e("🌳", "Deciduous Tree", "deciduous_tree", .animals, ["nature", "park", "tree"]),
        e("🌴", "Palm Tree", "palm_tree", .animals, ["beach", "tropical", "vacation"]),
        e("🌱", "Seedling", "seedling", .animals, ["grow", "plant", "new", "sprout"]),
        e("🌿", "Herb", "herb", .animals, ["leaf", "plant", "green"]),
        e("☘️", "Shamrock", "shamrock", .animals, ["clover", "irish", "green"]),
        e("🍀", "Four Leaf Clover", "four_leaf_clover", .animals, ["luck", "lucky", "green"]),
        e("🍁", "Maple Leaf", "maple_leaf", .animals, ["autumn", "fall", "canada"]),
        e("🍂", "Fallen Leaf", "fallen_leaf", .animals, ["autumn", "fall"]),
        e("🍃", "Leaf Fluttering in Wind", "leaves", .animals, ["wind", "nature", "green"]),
        e("🌸", "Cherry Blossom", "cherry_blossom", .animals, ["sakura", "spring", "flower", "pink"]),
        e("🌹", "Rose", "rose", .animals, ["flower", "love", "red"]),
        e("🌺", "Hibiscus", "hibiscus", .animals, ["flower", "tropical"]),
        e("🌻", "Sunflower", "sunflower", .animals, ["flower", "sun", "yellow"]),
        e("🌼", "Blossom", "blossom", .animals, ["flower", "spring"]),
        e("🌷", "Tulip", "tulip", .animals, ["flower", "spring"]),
        e("🍄", "Mushroom", "mushroom", .animals, ["fungi", "mario", "forest"]),
        e("🌾", "Sheaf of Rice", "ear_of_rice", .animals, ["grain", "harvest"]),
        e("🐚", "Spiral Shell", "shell", .animals, ["beach", "ocean", "zsh"]),
        e("🪸", "Coral", "coral", .animals, ["ocean", "reef"]),
        e("🐾", "Paw Prints", "feet", .animals, ["dog", "cat", "pet", "animal"]),
    ]

    private static let foodEntries: [EmojiPayload] = [
        e("🍎", "Red Apple", "apple", .food, ["fruit", "mac", "healthy", "teacher"]),
        e("🍏", "Green Apple", "green_apple", .food, ["fruit", "tart"]),
        e("🍐", "Pear", "pear", .food, ["fruit"]),
        e("🍊", "Tangerine", "tangerine", .food, ["orange", "citrus", "fruit"]),
        e("🍋", "Lemon", "lemon", .food, ["sour", "citrus", "yellow"]),
        e("🍌", "Banana", "banana", .food, ["fruit", "yellow"]),
        e("🍉", "Watermelon", "watermelon", .food, ["summer", "fruit"]),
        e("🍇", "Grapes", "grapes", .food, ["fruit", "wine"]),
        e("🍓", "Strawberry", "strawberry", .food, ["berry", "sweet", "fruit"]),
        e("🫐", "Blueberries", "blueberries", .food, ["berry", "fruit"]),
        e("🍈", "Melon", "melon", .food, ["fruit"]),
        e("🍒", "Cherries", "cherries", .food, ["fruit", "red", "sweet"]),
        e("🍑", "Peach", "peach", .food, ["fruit", "soft"]),
        e("🥭", "Mango", "mango", .food, ["tropical", "fruit"]),
        e("🍍", "Pineapple", "pineapple", .food, ["tropical", "fruit"]),
        e("🥥", "Coconut", "coconut", .food, ["tropical", "beach"]),
        e("🥝", "Kiwi Fruit", "kiwi_fruit", .food, ["fruit", "green"]),
        e("🍅", "Tomato", "tomato", .food, ["vegetable", "red", "pomodoro"]),
        e("🥑", "Avocado", "avocado", .food, ["toast", "guacamole", "green"]),
        e("🥦", "Broccoli", "broccoli", .food, ["vegetable", "green", "healthy"]),
        e("🥬", "Leafy Green", "leafy_green", .food, ["salad", "lettuce"]),
        e("🥒", "Cucumber", "cucumber", .food, ["pickle", "green"]),
        e("🌶️", "Hot Pepper", "hot_pepper", .food, ["spicy", "chili", "fire"]),
        e("🌽", "Ear of Corn", "corn", .food, ["vegetable", "yellow"]),
        e("🥕", "Carrot", "carrot", .food, ["vegetable", "orange"]),
        e("🧄", "Garlic", "garlic", .food, ["cook", "flavor"]),
        e("🧅", "Onion", "onion", .food, ["cook", "cry"]),
        e("🥔", "Potato", "potato", .food, ["fries", "spud"]),
        e("🥐", "Croissant", "croissant", .food, ["french", "pastry", "breakfast"]),
        e("🥯", "Bagel", "bagel", .food, ["breakfast", "bread"]),
        e("🍞", "Bread", "bread", .food, ["toast", "loaf", "bakery"]),
        e("🥖", "Baguette Bread", "baguette_bread", .food, ["french", "bread"]),
        e("🥨", "Pretzel", "pretzel", .food, ["snack", "twist"]),
        e("🧀", "Cheese Wedge", "cheese", .food, ["dairy", "yellow"]),
        e("🥚", "Egg", "egg", .food, ["breakfast", "easter"]),
        e("🍳", "Cooking", "fried_egg", .food, ["breakfast", "pan", "egg"]),
        e("🥞", "Pancakes", "pancakes", .food, ["breakfast", "syrup"]),
        e("🧇", "Waffle", "waffle", .food, ["breakfast", "sweet"]),
        e("🥓", "Bacon", "bacon", .food, ["breakfast", "meat"]),
        e("🥩", "Cut of Meat", "cut_of_meat", .food, ["steak", "beef", "bbq"]),
        e("🍗", "Poultry Leg", "poultry_leg", .food, ["chicken", "drumstick"]),
        e("🌭", "Hot Dog", "hotdog", .food, ["bbq", "sausage"]),
        e("🍔", "Hamburger", "hamburger", .food, ["burger", "fast food", "lunch"]),
        e("🍟", "French Fries", "fries", .food, ["fast food", "potato"]),
        e("🍕", "Pizza", "pizza", .food, ["slice", "cheese", "pepperoni", "lunch"]),
        e("🥪", "Sandwich", "sandwich", .food, ["lunch", "bread"]),
        e("🌮", "Taco", "taco", .food, ["mexican", "tuesday"]),
        e("🌯", "Burrito", "burrito", .food, ["mexican", "wrap"]),
        e("🥗", "Green Salad", "green_salad", .food, ["healthy", "lunch"]),
        e("🍝", "Spaghetti", "spaghetti", .food, ["pasta", "italian"]),
        e("🍜", "Steaming Bowl", "ramen", .food, ["noodles", "soup", "japanese"]),
        e("🍲", "Pot of Food", "stew", .food, ["soup", "hotpot"]),
        e("🍛", "Curry Rice", "curry", .food, ["indian", "japanese", "spicy"]),
        e("🍣", "Sushi", "sushi", .food, ["japanese", "fish", "dinner"]),
        e("🍱", "Bento Box", "bento", .food, ["japanese", "lunch"]),
        e("🥟", "Dumpling", "dumpling", .food, ["gyoza", "dim sum"]),
        e("🍚", "Cooked Rice", "rice", .food, ["bowl", "asian"]),
        e("🍿", "Popcorn", "popcorn", .food, ["movie", "drama", "snack"]),
        e("🍦", "Soft Ice Cream", "icecream", .food, ["dessert", "sweet", "summer"]),
        e("🍨", "Ice Cream", "ice_cream", .food, ["dessert", "sundae"]),
        e("🍩", "Doughnut", "doughnut", .food, ["donut", "sweet", "dessert"]),
        e("🍪", "Cookie", "cookie", .food, ["sweet", "dessert", "browser"]),
        e("🎂", "Birthday Cake", "birthday", .food, ["celebrate", "party", "dessert"]),
        e("🍰", "Shortcake", "cake", .food, ["slice", "dessert", "sweet"]),
        e("🧁", "Cupcake", "cupcake", .food, ["dessert", "sweet"]),
        e("🍫", "Chocolate Bar", "chocolate_bar", .food, ["candy", "sweet"]),
        e("🍬", "Candy", "candy", .food, ["sweet", "sugar"]),
        e("🍯", "Honey Pot", "honey_pot", .food, ["sweet", "bee"]),
        e("☕", "Hot Beverage", "coffee", .food, ["espresso", "cafe", "tea", "morning", "awake", "caffeinate"]),
        e("🍵", "Teacup Without Handle", "tea", .food, ["matcha", "green tea", "drink"]),
        e("🧋", "Bubble Tea", "bubble_tea", .food, ["boba", "drink", "sweet"]),
        e("🧃", "Beverage Box", "beverage_box", .food, ["juice", "drink"]),
        e("🥛", "Glass of Milk", "milk_glass", .food, ["drink", "dairy"]),
        e("🍺", "Beer Mug", "beer", .food, ["drink", "cheers", "pub"]),
        e("🍻", "Clinking Beer Mugs", "beers", .food, ["cheers", "celebrate", "drink"]),
        e("🥂", "Clinking Glasses", "clinking_glasses", .food, ["champagne", "cheers", "toast", "celebrate"]),
        e("🍷", "Wine Glass", "wine_glass", .food, ["drink", "red wine", "dinner"]),
        e("🍸", "Cocktail Glass", "cocktail", .food, ["martini", "drink"]),
        e("🍹", "Tropical Drink", "tropical_drink", .food, ["vacation", "summer", "cocktail"]),
        e("🥃", "Tumbler Glass", "tumbler_glass", .food, ["whiskey", "drink"]),
        e("🥤", "Cup with Straw", "cup_with_straw", .food, ["soda", "drink"]),
        e("🧊", "Ice", "ice", .food, ["cold", "cube", "chill"]),
    ]

    private static let travelEntries: [EmojiPayload] = [
        e("🌍", "Globe Showing Europe-Africa", "earth_africa", .travel, ["world", "earth", "planet", "global"]),
        e("🌎", "Globe Showing Americas", "earth_americas", .travel, ["world", "earth", "planet", "global"]),
        e("🌏", "Globe Showing Asia-Australia", "earth_asia", .travel, ["world", "earth", "planet", "global"]),
        e("🌐", "Globe with Meridians", "globe_with_meridians", .travel, ["web", "internet", "world", "i18n"]),
        e("🗺️", "World Map", "world_map", .travel, ["travel", "atlas", "geography"]),
        e("🧭", "Compass", "compass", .travel, ["safari", "navigate", "direction", "north"]),
        e("🏔️", "Snow-Capped Mountain", "mountain_snow", .travel, ["peak", "hike", "alps"]),
        e("⛰️", "Mountain", "mountain", .travel, ["nature", "hike", "climb"]),
        e("🌋", "Volcano", "volcano", .travel, ["lava", "eruption"]),
        e("🏕️", "Camping", "camping", .travel, ["tent", "outdoors", "nature"]),
        e("🏖️", "Beach with Umbrella", "beach_umbrella", .travel, ["vacation", "sand", "ocean", "summer"]),
        e("🏜️", "Desert", "desert", .travel, ["sand", "hot"]),
        e("🏝️", "Desert Island", "desert_island", .travel, ["vacation", "tropical"]),
        e("🏟️", "Stadium", "stadium", .travel, ["sports", "arena", "concert"]),
        e("🏛️", "Classical Building", "classical_building", .travel, ["museum", "bank", "history"]),
        e("🏗️", "Building Construction", "building_construction", .travel, ["wip", "crane", "build"]),
        e("🏠", "House", "house", .travel, ["home", "building"]),
        e("🏡", "House with Garden", "house_with_garden", .travel, ["home", "yard"]),
        e("🏢", "Office Building", "office", .travel, ["work", "corp", "city"]),
        e("🏥", "Hospital", "hospital", .travel, ["medical", "health"]),
        e("🏦", "Bank", "bank", .travel, ["money", "finance"]),
        e("🏨", "Hotel", "hotel", .travel, ["travel", "stay", "vacation"]),
        e("🏫", "School", "school", .travel, ["learn", "education"]),
        e("🏰", "Castle", "european_castle", .travel, ["royal", "fairytale"]),
        e("🗼", "Tokyo Tower", "tokyo_tower", .travel, ["japan", "landmark"]),
        e("🗽", "Statue of Liberty", "statue_of_liberty", .travel, ["nyc", "usa", "landmark"]),
        e("🌉", "Bridge at Night", "bridge_at_night", .travel, ["sf", "city", "golden gate"]),
        e("🌆", "Cityscape at Dusk", "city_sunset", .travel, ["skyline", "evening"]),
        e("🌃", "Night with Stars", "night_with_stars", .travel, ["city", "night"]),
        e("🚗", "Automobile", "car", .travel, ["drive", "road", "red car"]),
        e("🚕", "Taxi", "taxi", .travel, ["cab", "uber", "ride"]),
        e("🚙", "Sport Utility Vehicle", "blue_car", .travel, ["suv", "drive"]),
        e("🚌", "Bus", "bus", .travel, ["transit", "commute"]),
        e("🚑", "Ambulance", "ambulance", .travel, ["emergency", "medical"]),
        e("🚒", "Fire Engine", "fire_engine", .travel, ["emergency", "truck"]),
        e("🚓", "Police Car", "police_car", .travel, ["cop", "emergency"]),
        e("🚲", "Bicycle", "bike", .travel, ["cycle", "ride", "commute"]),
        e("🛴", "Kick Scooter", "kick_scooter", .travel, ["ride", "city"]),
        e("🏍️", "Motorcycle", "motorcycle", .travel, ["bike", "fast"]),
        e("🚂", "Locomotive", "steam_locomotive", .travel, ["train", "rail"]),
        e("🚄", "High-Speed Train", "bullettrain_side", .travel, ["shinkansen", "fast", "rail"]),
        e("🚇", "Metro", "metro", .travel, ["subway", "train", "transit"]),
        e("✈️", "Airplane", "airplane", .travel, ["flight", "trip", "vacation", "fly"]),
        e("🛫", "Airplane Departure", "flight_departure", .travel, ["takeoff", "travel", "trip"]),
        e("🛬", "Airplane Arrival", "flight_arrival", .travel, ["landing", "travel"]),
        e("🚁", "Helicopter", "helicopter", .travel, ["fly", "chopper"]),
        e("🚀", "Rocket", "rocket", .travel, ["launch", "ship", "deploy", "space", "fast", "startup"]),
        e("🛸", "Flying Saucer", "flying_saucer", .travel, ["ufo", "alien", "space"]),
        e("🛰️", "Satellite", "satellite", .travel, ["space", "orbit", "gps"]),
        e("⛵", "Sailboat", "boat", .travel, ["sailing", "sea", "yacht"]),
        e("🚢", "Ship", "ship", .travel, ["cruise", "boat", "ocean"]),
        e("⚓", "Anchor", "anchor", .travel, ["boat", "sea", "stable"]),
        e("⛽", "Fuel Pump", "fuelpump", .travel, ["gas", "petrol", "car"]),
        e("🚦", "Vertical Traffic Light", "vertical_traffic_light", .travel, ["signal", "stop", "go"]),
        e("🚧", "Construction", "construction", .travel, ["wip", "warning", "road"]),
        e("☀️", "Sun", "sunny", .travel, ["weather", "bright", "day", "light mode"]),
        e("🌤️", "Sun Behind Small Cloud", "mostly_sunny", .travel, ["weather", "partly"]),
        e("⛅", "Sun Behind Cloud", "partly_sunny", .travel, ["weather", "cloudy"]),
        e("☁️", "Cloud", "cloud", .travel, ["weather", "icloud", "server"]),
        e("🌧️", "Cloud with Rain", "rain_cloud", .travel, ["weather", "rain"]),
        e("⛈️", "Cloud with Lightning and Rain", "thunder_cloud_and_rain", .travel, ["storm", "weather"]),
        e("🌈", "Rainbow", "rainbow", .travel, ["colors", "pride", "sky"]),
        e("❄️", "Snowflake", "snowflake", .travel, ["winter", "cold", "freeze"]),
        e("🌙", "Crescent Moon", "crescent_moon", .travel, ["night", "dark mode", "sleep"]),
        e("🌚", "New Moon Face", "new_moon_with_face", .travel, ["night", "moon"]),
        e("🌕", "Full Moon", "full_moon", .travel, ["night", "moon"]),
        e("⭐", "Star", "star", .travel, ["favorite", "rating", "bookmark", "gold"]),
        e("🌟", "Glowing Star", "star2", .travel, ["shine", "sparkle", "awesome"]),
        e("🌠", "Shooting Star", "shooting_star", .travel, ["wish", "night", "space"]),
        e("🔥", "Fire", "fire", .travel, ["hot", "lit", "flame", "trending", "streak", "awesome"]),
        e("💧", "Droplet", "droplet", .travel, ["water", "rain", "tear"]),
        e("🌊", "Water Wave", "ocean", .travel, ["sea", "surf", "beach"]),
        e("⏱️", "Stopwatch", "stopwatch", .travel, ["timer", "time", "fast", "speed"]),
        e("⏰", "Alarm Clock", "alarm_clock", .travel, ["time", "wake", "reminder"]),
        e("⏳", "Hourglass Not Done", "hourglass_flowing_sand", .travel, ["wait", "loading", "time"]),
        e("⌛", "Hourglass Done", "hourglass", .travel, ["time", "done", "expired"]),
        e("⌚", "Watch", "watch", .travel, ["time", "apple watch", "clock"]),
        e("🕐", "One O'Clock", "clock1", .travel, ["time", "hour"]),
    ]

    private static let activityEntries: [EmojiPayload] = [
        e("🎉", "Party Popper", "tada", .activities, ["celebrate", "congrats", "hooray", "launch", "shipped"]),
        e("🎊", "Confetti Ball", "confetti_ball", .activities, ["party", "celebrate"]),
        e("🎈", "Balloon", "balloon", .activities, ["party", "birthday"]),
        e("🎁", "Wrapped Gift", "gift", .activities, ["present", "birthday", "reward"]),
        e("🎀", "Ribbon", "ribbon", .activities, ["bow", "gift"]),
        e("🎃", "Jack-O-Lantern", "jack_o_lantern", .activities, ["halloween", "pumpkin"]),
        e("🎆", "Fireworks", "fireworks", .activities, ["new year", "celebrate"]),
        e("🎇", "Sparkler", "sparkler", .activities, ["celebrate", "lights"]),
        e("🧨", "Firecracker", "firecracker", .activities, ["boom", "celebrate"]),
        e("✨", "Sparkles", "sparkles", .activities, ["ai", "magic", "new", "clean", "shiny", "polish"]),
        e("🏆", "Trophy", "trophy", .activities, ["win", "champion", "award", "first"]),
        e("🥇", "1st Place Medal", "1st_place_medal", .activities, ["gold", "winner", "first"]),
        e("🥈", "2nd Place Medal", "2nd_place_medal", .activities, ["silver", "second"]),
        e("🥉", "3rd Place Medal", "3rd_place_medal", .activities, ["bronze", "third"]),
        e("🏅", "Sports Medal", "medal_sports", .activities, ["award", "win"]),
        e("🎖️", "Military Medal", "medal_military", .activities, ["honor", "award"]),
        e("⚽", "Soccer Ball", "soccer", .activities, ["football", "sport", "goal"]),
        e("🏀", "Basketball", "basketball", .activities, ["nba", "sport", "hoop"]),
        e("🏈", "American Football", "football", .activities, ["nfl", "sport"]),
        e("⚾", "Baseball", "baseball", .activities, ["mlb", "sport"]),
        e("🎾", "Tennis", "tennis", .activities, ["racket", "sport"]),
        e("🏐", "Volleyball", "volleyball", .activities, ["beach", "sport"]),
        e("🏉", "Rugby Football", "rugby_football", .activities, ["sport"]),
        e("🏓", "Ping Pong", "ping_pong", .activities, ["table tennis", "sport"]),
        e("🏸", "Badminton", "badminton", .activities, ["sport"]),
        e("🏒", "Ice Hockey", "ice_hockey", .activities, ["sport", "puck"]),
        e("🥊", "Boxing Glove", "boxing_glove", .activities, ["fight", "sport"]),
        e("⛳", "Flag in Hole", "golf", .activities, ["sport", "hole"]),
        e("🏄", "Person Surfing", "surfer", .activities, ["wave", "beach", "sport"]),
        e("🏊", "Person Swimming", "swimmer", .activities, ["pool", "sport"]),
        e("🚴", "Person Biking", "bicyclist", .activities, ["cycling", "sport"]),
        e("⛷️", "Skier", "skier", .activities, ["snow", "winter", "sport"]),
        e("🏂", "Snowboarder", "snowboarder", .activities, ["snow", "winter"]),
        e("🏋️", "Person Lifting Weights", "weight_lifter", .activities, ["gym", "workout", "fitness"]),
        e("🎯", "Bullseye", "dart", .activities, ["target", "goal", "focus", "accurate"]),
        e("🎮", "Video Game", "video_game", .activities, ["controller", "gaming", "play"]),
        e("🕹️", "Joystick", "joystick", .activities, ["arcade", "retro", "game"]),
        e("🎲", "Game Die", "game_die", .activities, ["random", "dice", "chance", "dnd"]),
        e("♟️", "Chess Pawn", "chess_pawn", .activities, ["strategy", "game"]),
        e("🧩", "Puzzle Piece", "jigsaw", .activities, ["plugin", "extension", "solve"]),
        e("🎭", "Performing Arts", "performing_arts", .activities, ["theater", "drama", "masks"]),
        e("🎨", "Artist Palette", "art", .activities, ["design", "color", "theme", "ui", "creative"]),
        e("🎬", "Clapper Board", "clapper", .activities, ["movie", "video", "film", "action"]),
        e("🎤", "Microphone", "microphone", .activities, ["voice", "podcast", "audio", "sing", "dictation"]),
        e("🎧", "Headphone", "headphones", .activities, ["music", "audio", "listen", "airpods"]),
        e("🎼", "Musical Score", "musical_score", .activities, ["music", "song"]),
        e("🎹", "Musical Keyboard", "musical_keyboard", .activities, ["piano", "synth", "music"]),
        e("🥁", "Drum", "drum", .activities, ["beat", "music"]),
        e("🎸", "Guitar", "guitar", .activities, ["rock", "music"]),
        e("🎺", "Trumpet", "trumpet", .activities, ["jazz", "brass", "music"]),
        e("🎻", "Violin", "violin", .activities, ["classical", "music"]),
        e("🎟️", "Admission Tickets", "tickets", .activities, ["event", "movie", "pass"]),
        e("🎫", "Ticket", "ticket", .activities, ["issue", "jira", "event"]),
        e("🎳", "Bowling", "bowling", .activities, ["strike", "game"]),
        e("🪁", "Kite", "kite", .activities, ["wind", "fly"]),
    ]

    private static let objectEntries: [EmojiPayload] = [
        e("💻", "Laptop", "computer", .objects, ["mac", "macbook", "code", "dev", "work", "apple"]),
        e("🖥️", "Desktop Computer", "desktop_computer", .objects, ["imac", "mac", "monitor", "screen", "studio"]),
        e("🖨️", "Printer", "printer", .objects, ["paper", "office"]),
        e("⌨️", "Keyboard", "keyboard", .objects, ["type", "shortcut", "hotkey", "mac"]),
        e("🖱️", "Computer Mouse", "computer_mouse", .objects, ["click", "cursor"]),
        e("🖲️", "Trackball", "trackball", .objects, ["pointer"]),
        e("💽", "Computer Disk", "minidisc", .objects, ["storage", "save"]),
        e("💾", "Floppy Disk", "floppy_disk", .objects, ["save", "backup", "retro"]),
        e("💿", "Optical Disk", "cd", .objects, ["music", "disc"]),
        e("📀", "DVD", "dvd", .objects, ["movie", "disc"]),
        e("📱", "Mobile Phone", "iphone", .objects, ["phone", "ios", "apple", "cell"]),
        e("📲", "Mobile Phone with Arrow", "calling", .objects, ["phone", "sync"]),
        e("☎️", "Telephone", "phone", .objects, ["call", "contact"]),
        e("🔋", "Battery", "battery", .objects, ["power", "charge", "energy"]),
        e("🪫", "Low Battery", "low_battery", .objects, ["power", "empty", "tired"]),
        e("🔌", "Electric Plug", "electric_plug", .objects, ["power", "plugin", "connect"]),
        e("💡", "Light Bulb", "bulb", .objects, ["idea", "tip", "smart", "think", "insight"]),
        e("🔦", "Flashlight", "flashlight", .objects, ["light", "search"]),
        e("🕯️", "Candle", "candle", .objects, ["light", "cozy"]),
        e("📷", "Camera", "camera", .objects, ["photo", "picture", "snap"]),
        e("📸", "Camera with Flash", "camera_flash", .objects, ["screenshot", "photo"]),
        e("📹", "Video Camera", "video_camera", .objects, ["record", "film"]),
        e("🎥", "Movie Camera", "movie_camera", .objects, ["cinema", "video"]),
        e("📺", "Television", "tv", .objects, ["screen", "watch", "show"]),
        e("📻", "Radio", "radio", .objects, ["music", "broadcast"]),
        e("🔬", "Microscope", "microscope", .objects, ["science", "research", "lab", "inspect"]),
        e("🔭", "Telescope", "telescope", .objects, ["space", "explore", "vision"]),
        e("📡", "Satellite Antenna", "satellite_antenna", .objects, ["signal", "network", "api"]),
        e("🧲", "Magnet", "magnet", .objects, ["attract", "pull"]),
        e("🧪", "Test Tube", "test_tube", .objects, ["science", "experiment", "beta", "test"]),
        e("🧬", "DNA", "dna", .objects, ["genetics", "biology", "science"]),
        e("🩺", "Stethoscope", "stethoscope", .objects, ["doctor", "health", "diagnose"]),
        e("💊", "Pill", "pill", .objects, ["medicine", "health"]),
        e("🩹", "Adhesive Bandage", "adhesive_bandage", .objects, ["fix", "patch", "hotfix", "heal"]),
        e("🔧", "Wrench", "wrench", .objects, ["fix", "tool", "settings", "repair"]),
        e("🔨", "Hammer", "hammer", .objects, ["build", "tool", "construct"]),
        e("⚒️", "Hammer and Pick", "hammer_and_pick", .objects, ["tools", "build", "work"]),
        e("🛠️", "Hammer and Wrench", "hammer_and_wrench", .objects, ["tools", "settings", "config", "refactor"]),
        e("⚙️", "Gear", "gear", .objects, ["settings", "config", "preferences", "system", "cog"]),
        e("🔩", "Nut and Bolt", "nut_and_bolt", .objects, ["hardware", "build"]),
        e("🪛", "Screwdriver", "screwdriver", .objects, ["tool", "fix"]),
        e("🪚", "Carpentry Saw", "carpentry_saw", .objects, ["tool", "cut"]),
        e("🧰", "Toolbox", "toolbox", .objects, ["tools", "kit", "utils"]),
        e("⚖️", "Balance Scale", "balance_scale", .objects, ["law", "fair", "weight", "tradeoff"]),
        e("🔗", "Link", "link", .objects, ["url", "chain", "web", "copy link"]),
        e("⛓️", "Chains", "chains", .objects, ["block", "lock", "link"]),
        e("📎", "Paperclip", "paperclip", .objects, ["attach", "file", "clip"]),
        e("🖇️", "Linked Paperclips", "paperclips", .objects, ["attach", "files"]),
        e("✂️", "Scissors", "scissors", .objects, ["cut", "trim", "edit"]),
        e("📏", "Straight Ruler", "straight_ruler", .objects, ["measure", "layout", "pixel"]),
        e("📐", "Triangular Ruler", "triangular_ruler", .objects, ["geometry", "design", "align"]),
        e("📌", "Pushpin", "pushpin", .objects, ["pin", "note", "location", "save"]),
        e("📍", "Round Pushpin", "round_pushpin", .objects, ["pin", "map", "location"]),
        e("🔒", "Locked", "lock", .objects, ["security", "private", "password", "auth", "secure"]),
        e("🔓", "Unlocked", "unlock", .objects, ["open", "public", "access"]),
        e("🔐", "Locked with Key", "lock_with_ink_pen", .objects, ["security", "encrypted", "keychain"]),
        e("🔑", "Key", "key", .objects, ["password", "token", "secret", "ssh", "auth"]),
        e("🗝️", "Old Key", "old_key", .objects, ["secret", "access"]),
        e("🛡️", "Shield", "shield", .objects, ["security", "protect", "safe", "privacy"]),
        e("🔍", "Magnifying Glass Tilted Left", "mag", .objects, ["search", "find", "zoom", "lookup"]),
        e("🔎", "Magnifying Glass Tilted Right", "mag_right", .objects, ["search", "inspect", "find"]),
        e("📚", "Books", "books", .objects, ["docs", "read", "library", "learn"]),
        e("📖", "Open Book", "book", .objects, ["read", "docs", "guide"]),
        e("📕", "Closed Book", "closed_book", .objects, ["read", "red"]),
        e("📗", "Green Book", "green_book", .objects, ["read"]),
        e("📘", "Blue Book", "blue_book", .objects, ["read", "manual"]),
        e("📙", "Orange Book", "orange_book", .objects, ["read"]),
        e("📓", "Notebook", "notebook", .objects, ["notes", "journal"]),
        e("📒", "Ledger", "ledger", .objects, ["accounting", "notes"]),
        e("📝", "Memo", "memo", .objects, ["note", "write", "edit", "docs", "todo"]),
        e("📄", "Page Facing Up", "page_facing_up", .objects, ["file", "doc", "document", "text"]),
        e("📃", "Page with Curl", "page_with_curl", .objects, ["doc", "file"]),
        e("📑", "Bookmark Tabs", "bookmark_tabs", .objects, ["tabs", "index"]),
        e("🔖", "Bookmark", "bookmark", .objects, ["save", "tag", "favorite"]),
        e("🗂️", "Card Index Dividers", "card_index_dividers", .objects, ["organize", "archive", "tabs"]),
        e("📁", "File Folder", "file_folder", .objects, ["directory", "finder", "folder"]),
        e("📂", "Open File Folder", "open_file_folder", .objects, ["directory", "finder", "open"]),
        e("🗃️", "Card File Box", "card_file_box", .objects, ["archive", "storage"]),
        e("🗑️", "Wastebasket", "wastebasket", .objects, ["trash", "delete", "remove", "bin"]),
        e("📋", "Clipboard", "clipboard", .objects, ["copy", "paste", "history", "tasks"]),
        e("📅", "Calendar", "date", .objects, ["schedule", "event", "meeting", "day"]),
        e("📆", "Tear-Off Calendar", "calendar", .objects, ["date", "schedule"]),
        e("🗓️", "Spiral Calendar", "spiral_calendar", .objects, ["plan", "date"]),
        e("📈", "Chart Increasing", "chart_with_upwards_trend", .objects, ["growth", "analytics", "metrics", "up", "stonks"]),
        e("📉", "Chart Decreasing", "chart_with_downwards_trend", .objects, ["drop", "analytics", "down"]),
        e("📊", "Bar Chart", "bar_chart", .objects, ["stats", "data", "dashboard", "report"]),
        e("✉️", "Envelope", "envelope", .objects, ["email", "mail", "message"]),
        e("📧", "E-Mail", "e-mail", .objects, ["email", "inbox"]),
        e("📩", "Envelope with Arrow", "envelope_with_arrow", .objects, ["send", "mail"]),
        e("📬", "Open Mailbox with Raised Flag", "mailbox_with_mail", .objects, ["inbox", "mail"]),
        e("📦", "Package", "package", .objects, ["box", "ship", "release", "npm", "spm", "delivery"]),
        e("🏷️", "Label", "label", .objects, ["tag", "price", "version"]),
        e("💰", "Money Bag", "moneybag", .objects, ["cash", "dollar", "rich", "revenue"]),
        e("💵", "Dollar Banknote", "dollar", .objects, ["money", "cash", "usd"]),
        e("💳", "Credit Card", "credit_card", .objects, ["pay", "billing", "card"]),
        e("💎", "Gem Stone", "gem", .objects, ["diamond", "ruby", "quality", "premium"]),
        e("🔔", "Bell", "bell", .objects, ["notification", "alert", "ring", "reminder"]),
        e("🔕", "Bell with Slash", "no_bell", .objects, ["mute", "silent", "dnd"]),
        e("📣", "Megaphone", "mega", .objects, ["announce", "launch", "marketing"]),
        e("📢", "Loudspeaker", "loudspeaker", .objects, ["announce", "broadcast"]),
        e("💬", "Speech Balloon", "speech_balloon", .objects, ["chat", "comment", "message", "slack"]),
        e("💭", "Thought Balloon", "thought_balloon", .objects, ["think", "idea"]),
        e("🗨️", "Left Speech Bubble", "left_speech_bubble", .objects, ["chat", "talk"]),
        e("✏️", "Pencil", "pencil2", .objects, ["edit", "write", "draw"]),
        e("🖊️", "Pen", "pen", .objects, ["write", "sign"]),
        e("🖌️", "Paintbrush", "paintbrush", .objects, ["art", "style", "design"]),
        e("🧹", "Broom", "broom", .objects, ["clean", "cleanup", "sweep", "refactor"]),
        e("🪟", "Window", "window", .objects, ["ui", "mac", "glass", "pane"]),
        e("🪞", "Mirror", "mirror", .objects, ["reflect", "glass"]),
    ]

    private static let symbolEntries: [EmojiPayload] = [
        e("❤️", "Red Heart", "heart", .symbols, ["love", "like", "favorite", "care"]),
        e("🧡", "Orange Heart", "orange_heart", .symbols, ["love", "warm"]),
        e("💛", "Yellow Heart", "yellow_heart", .symbols, ["love", "happy", "friend"]),
        e("💚", "Green Heart", "green_heart", .symbols, ["love", "nature", "healthy"]),
        e("💙", "Blue Heart", "blue_heart", .symbols, ["love", "trust", "calm"]),
        e("💜", "Purple Heart", "purple_heart", .symbols, ["love", "bts", "royal"]),
        e("🖤", "Black Heart", "black_heart", .symbols, ["love", "dark", "goth"]),
        e("🤍", "White Heart", "white_heart", .symbols, ["love", "pure", "clean"]),
        e("🤎", "Brown Heart", "brown_heart", .symbols, ["love", "warm"]),
        e("🩷", "Pink Heart", "pink_heart", .symbols, ["love", "cute"]),
        e("🩵", "Light Blue Heart", "light_blue_heart", .symbols, ["love", "sky"]),
        e("🩶", "Grey Heart", "grey_heart", .symbols, ["love", "neutral"]),
        e("💔", "Broken Heart", "broken_heart", .symbols, ["sad", "breakup", "hurt"]),
        e("❤️‍🔥", "Heart on Fire", "heart_on_fire", .symbols, ["passion", "love", "hot"]),
        e("💕", "Two Hearts", "two_hearts", .symbols, ["love", "cute"]),
        e("💞", "Revolving Hearts", "revolving_hearts", .symbols, ["love"]),
        e("💓", "Beating Heart", "heartbeat", .symbols, ["love", "pulse"]),
        e("💗", "Growing Heart", "heartpulse", .symbols, ["love", "excited"]),
        e("💖", "Sparkling Heart", "sparkling_heart", .symbols, ["love", "shine"]),
        e("💘", "Heart with Arrow", "cupid", .symbols, ["love", "valentine"]),
        e("💯", "Hundred Points", "100", .symbols, ["perfect", "score", "agree", "facts", "keep it real"]),
        e("💢", "Anger Symbol", "anger", .symbols, ["mad", "anime"]),
        e("💥", "Collision", "boom", .symbols, ["explosion", "crash", "impact", "bang"]),
        e("💫", "Dizzy", "dizzy", .symbols, ["sparkle", "star", "magic"]),
        e("💦", "Sweat Droplets", "sweat_drops", .symbols, ["water", "work", "splash"]),
        e("💨", "Dashing Away", "dash", .symbols, ["fast", "wind", "speed", "run"]),
        e("💤", "ZZZ", "zzz", .symbols, ["sleep", "tired", "nap", "snore"]),
        e("✅", "Check Mark Button", "white_check_mark", .symbols, ["check", "done", "pass", "ok", "yes", "approved", "verified"]),
        e("☑️", "Check Box with Check", "ballot_box_with_check", .symbols, ["check", "done", "task"]),
        e("✔️", "Check Mark", "heavy_check_mark", .symbols, ["check", "yes", "tick", "done"]),
        e("❌", "Cross Mark", "x", .symbols, ["no", "fail", "error", "cancel", "wrong", "close"]),
        e("❎", "Cross Mark Button", "negative_squared_cross_mark", .symbols, ["no", "close"]),
        e("➕", "Plus", "heavy_plus_sign", .symbols, ["add", "new", "more"]),
        e("➖", "Minus", "heavy_minus_sign", .symbols, ["remove", "subtract", "less"]),
        e("➗", "Divide", "heavy_division_sign", .symbols, ["math"]),
        e("✖️", "Multiply", "heavy_multiplication_x", .symbols, ["math", "times"]),
        e("🟰", "Heavy Equals Sign", "heavy_equals_sign", .symbols, ["math", "equal"]),
        e("♾️", "Infinity", "infinity", .symbols, ["forever", "loop", "indefinite"]),
        e("❓", "Red Question Mark", "question", .symbols, ["help", "ask", "what"]),
        e("❔", "White Question Mark", "grey_question", .symbols, ["help", "ask"]),
        e("❗", "Red Exclamation Mark", "exclamation", .symbols, ["important", "alert", "bang"]),
        e("❕", "White Exclamation Mark", "grey_exclamation", .symbols, ["alert"]),
        e("‼️", "Double Exclamation Mark", "bangbang", .symbols, ["urgent", "alert"]),
        e("⁉️", "Exclamation Question Mark", "interrobang", .symbols, ["what", "shock"]),
        e("⚠️", "Warning", "warning", .symbols, ["caution", "alert", "danger", "attention"]),
        e("🚫", "Prohibited", "no_entry_sign", .symbols, ["ban", "stop", "blocked", "no"]),
        e("⛔", "No Entry", "no_entry", .symbols, ["stop", "blocked"]),
        e("🛑", "Stop Sign", "stop_sign", .symbols, ["halt", "stop"]),
        e("♻️", "Recycling Symbol", "recycle", .symbols, ["green", "reuse", "refactor", "eco"]),
        e("✳️", "Eight-Spoked Asterisk", "eight_spoked_asterisk", .symbols, ["star", "claude", "symbol"]),
        e("✴️", "Eight-Pointed Star", "eight_pointed_black_star", .symbols, ["star"]),
        e("❇️", "Sparkle", "sparkle", .symbols, ["shine", "clean"]),
        e("⚡", "High Voltage", "zap", .symbols, ["lightning", "fast", "power", "energy", "bolt", "speed"]),
        e("🔴", "Red Circle", "red_circle", .symbols, ["dot", "live", "record", "error"]),
        e("🟠", "Orange Circle", "orange_circle", .symbols, ["dot", "warning"]),
        e("🟡", "Yellow Circle", "yellow_circle", .symbols, ["dot", "pending"]),
        e("🟢", "Green Circle", "green_circle", .symbols, ["dot", "online", "ok", "active"]),
        e("🔵", "Blue Circle", "blue_circle", .symbols, ["dot", "info"]),
        e("🟣", "Purple Circle", "purple_circle", .symbols, ["dot"]),
        e("⚫", "Black Circle", "black_circle", .symbols, ["dot", "dark"]),
        e("⚪", "White Circle", "white_circle", .symbols, ["dot", "light"]),
        e("⬆️", "Up Arrow", "arrow_up", .symbols, ["north", "up"]),
        e("↗️", "Up-Right Arrow", "arrow_upper_right", .symbols, ["external", "open"]),
        e("➡️", "Right Arrow", "arrow_right", .symbols, ["next", "east", "forward"]),
        e("↘️", "Down-Right Arrow", "arrow_lower_right", .symbols, ["down"]),
        e("⬇️", "Down Arrow", "arrow_down", .symbols, ["south", "down"]),
        e("↙️", "Down-Left Arrow", "arrow_lower_left", .symbols, ["down"]),
        e("⬅️", "Left Arrow", "arrow_left", .symbols, ["back", "previous", "west"]),
        e("↖️", "Up-Left Arrow", "arrow_upper_left", .symbols, ["up"]),
        e("↕️", "Up-Down Arrow", "arrow_up_down", .symbols, ["vertical", "resize"]),
        e("↔️", "Left-Right Arrow", "left_right_arrow", .symbols, ["horizontal", "swap"]),
        e("↩️", "Right Arrow Curving Left", "leftwards_arrow_with_hook", .symbols, ["return", "enter", "undo", "reply"]),
        e("↪️", "Left Arrow Curving Right", "arrow_right_hook", .symbols, ["redo", "forward"]),
        e("🔄", "Counterclockwise Arrows Button", "arrows_counterclockwise", .symbols, ["refresh", "reload", "sync", "repeat"]),
        e("🔁", "Repeat Button", "repeat", .symbols, ["loop", "retweet"]),
        e("🔀", "Shuffle Tracks Button", "twisted_rightwards_arrows", .symbols, ["random", "shuffle"]),
        e("▶️", "Play Button", "arrow_forward", .symbols, ["start", "run", "video"]),
        e("⏸️", "Pause Button", "pause_button", .symbols, ["hold", "wait"]),
        e("⏹️", "Stop Button", "stop_button", .symbols, ["halt", "end"]),
        e("⏭️", "Next Track Button", "next_track_button", .symbols, ["skip", "next"]),
        e("⏮️", "Last Track Button", "previous_track_button", .symbols, ["back", "previous"]),
        e("🔊", "Speaker High Volume", "loud_sound", .symbols, ["audio", "sound", "volume"]),
        e("🔉", "Speaker Medium Volume", "sound", .symbols, ["audio", "volume"]),
        e("🔇", "Muted Speaker", "mute", .symbols, ["silence", "quiet", "no sound"]),
        e("🆕", "NEW Button", "new", .symbols, ["fresh", "release", "launch"]),
        e("🆙", "UP! Button", "up", .symbols, ["upgrade", "level up"]),
        e("🆒", "COOL Button", "cool", .symbols, ["nice", "awesome"]),
        e("🆓", "FREE Button", "free", .symbols, ["gratis", "open"]),
        e("🆗", "OK Button", "ok", .symbols, ["okay", "good", "fine"]),
        e("🆘", "SOS Button", "sos", .symbols, ["help", "emergency"]),
        e("ℹ️", "Information", "information_source", .symbols, ["info", "help", "about"]),
        e("©️", "Copyright", "copyright", .symbols, ["legal", "ip"]),
        e("®️", "Registered", "registered", .symbols, ["trademark", "legal"]),
        e("™️", "Trade Mark", "tm", .symbols, ["brand", "legal"]),
        e("#️⃣", "Keycap #", "hash", .symbols, ["hashtag", "number", "channel"]),
        e("0️⃣", "Keycap 0", "zero", .symbols, ["number", "0"]),
        e("1️⃣", "Keycap 1", "one", .symbols, ["number", "1"]),
        e("2️⃣", "Keycap 2", "two", .symbols, ["number", "2"]),
        e("3️⃣", "Keycap 3", "three", .symbols, ["number", "3"]),
        e("🎵", "Musical Note", "musical_note", .symbols, ["song", "music", "audio"]),
        e("🎶", "Musical Notes", "notes", .symbols, ["song", "music", "melody"]),
        e("⌘", "Place of Interest Sign", "command", .symbols, ["cmd", "mac", "apple", "shortcut", "key"]),
    ]

    private static let flagEntries: [EmojiPayload] = [
        e("🏁", "Chequered Flag", "checkered_flag", .flags, ["finish", "race", "done"]),
        e("🚩", "Triangular Flag", "triangular_flag_on_post", .flags, ["red flag", "warning", "milestone"]),
        e("🎌", "Crossed Flags", "crossed_flags", .flags, ["japan", "celebrate"]),
        e("🏴", "Black Flag", "black_flag", .flags, ["flag"]),
        e("🏳️", "White Flag", "white_flag", .flags, ["surrender", "peace"]),
        e("🏳️‍🌈", "Rainbow Flag", "rainbow_flag", .flags, ["pride", "lgbtq"]),
        e("🏴‍☠️", "Pirate Flag", "pirate_flag", .flags, ["arrr", "skull"]),
        e("🇺🇸", "United States", "us", .flags, ["usa", "america", "english"]),
        e("🇨🇦", "Canada", "canada", .flags, ["ca", "maple"]),
        e("🇲🇽", "Mexico", "mexico", .flags, ["mx"]),
        e("🇧🇷", "Brazil", "brazil", .flags, ["br"]),
        e("🇦🇷", "Argentina", "argentina", .flags, ["ar"]),
        e("🇨🇱", "Chile", "chile", .flags, ["cl"]),
        e("🇨🇴", "Colombia", "colombia", .flags, ["co"]),
        e("🇬🇧", "United Kingdom", "gb", .flags, ["uk", "britain", "england", "london"]),
        e("🇮🇪", "Ireland", "ireland", .flags, ["ie", "dublin"]),
        e("🇫🇷", "France", "fr", .flags, ["paris", "french"]),
        e("🇩🇪", "Germany", "de", .flags, ["berlin", "german"]),
        e("🇪🇸", "Spain", "es", .flags, ["madrid", "spanish"]),
        e("🇵🇹", "Portugal", "portugal", .flags, ["pt", "lisbon"]),
        e("🇮🇹", "Italy", "it", .flags, ["rome", "italian"]),
        e("🇳🇱", "Netherlands", "netherlands", .flags, ["nl", "holland", "dutch", "amsterdam"]),
        e("🇧🇪", "Belgium", "belgium", .flags, ["be", "brussels"]),
        e("🇨🇭", "Switzerland", "switzerland", .flags, ["ch", "swiss", "zurich"]),
        e("🇦🇹", "Austria", "austria", .flags, ["at", "vienna"]),
        e("🇸🇪", "Sweden", "sweden", .flags, ["se", "stockholm"]),
        e("🇳🇴", "Norway", "norway", .flags, ["no", "oslo"]),
        e("🇩🇰", "Denmark", "denmark", .flags, ["dk", "copenhagen"]),
        e("🇫🇮", "Finland", "finland", .flags, ["fi", "helsinki"]),
        e("🇮🇸", "Iceland", "iceland", .flags, ["is", "reykjavik"]),
        e("🇵🇱", "Poland", "poland", .flags, ["pl", "warsaw"]),
        e("🇨🇿", "Czechia", "czech_republic", .flags, ["cz", "prague"]),
        e("🇬🇷", "Greece", "greece", .flags, ["gr", "athens"]),
        e("🇹🇷", "Türkiye", "tr", .flags, ["turkey", "istanbul"]),
        e("🇺🇦", "Ukraine", "ukraine", .flags, ["ua", "kyiv"]),
        e("🇮🇱", "Israel", "israel", .flags, ["il", "tel aviv"]),
        e("🇦🇪", "United Arab Emirates", "united_arab_emirates", .flags, ["ae", "dubai", "uae"]),
        e("🇸🇦", "Saudi Arabia", "saudi_arabia", .flags, ["sa"]),
        e("🇪🇬", "Egypt", "egypt", .flags, ["eg", "cairo"]),
        e("🇿🇦", "South Africa", "south_africa", .flags, ["za"]),
        e("🇳🇬", "Nigeria", "nigeria", .flags, ["ng"]),
        e("🇰🇪", "Kenya", "kenya", .flags, ["ke", "nairobi"]),
        e("🇮🇳", "India", "india", .flags, ["in", "delhi", "mumbai"]),
        e("🇵🇰", "Pakistan", "pakistan", .flags, ["pk"]),
        e("🇨🇳", "China", "cn", .flags, ["beijing", "chinese"]),
        e("🇹🇼", "Taiwan", "taiwan", .flags, ["tw", "taipei"]),
        e("🇭🇰", "Hong Kong", "hong_kong", .flags, ["hk"]),
        e("🇯🇵", "Japan", "jp", .flags, ["tokyo", "japanese"]),
        e("🇰🇷", "South Korea", "kr", .flags, ["seoul", "korean"]),
        e("🇸🇬", "Singapore", "singapore", .flags, ["sg"]),
        e("🇹🇭", "Thailand", "thailand", .flags, ["th", "bangkok"]),
        e("🇻🇳", "Vietnam", "vietnam", .flags, ["vn"]),
        e("🇮🇩", "Indonesia", "indonesia", .flags, ["id", "bali", "jakarta"]),
        e("🇵🇭", "Philippines", "philippines", .flags, ["ph", "manila"]),
        e("🇲🇾", "Malaysia", "malaysia", .flags, ["my"]),
        e("🇦🇺", "Australia", "australia", .flags, ["au", "sydney", "aussie"]),
        e("🇳🇿", "New Zealand", "new_zealand", .flags, ["nz", "kiwi"]),
        e("🇪🇺", "European Union", "eu", .flags, ["europe"]),
        e("🇺🇳", "United Nations", "united_nations", .flags, ["un", "world"]),
    ]
}
