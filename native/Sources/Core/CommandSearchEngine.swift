import Foundation

/// Zero-dependency, `Sendable`, Unicode-aware local command & omnibox matcher.
///
/// Enforces Contract D, `PRIVACY.md`, and Phase 2 ranking rules:
/// - Unicode case-insensitive + diacritic-insensitive folding (handles accented characters,
///   CJK, emoji, and arbitrary pattern lengths with zero 32-char Bitap cap).
/// - Fast zero-allocation UTF-8 ASCII matching path with automatic Unicode folding fallback
///   when non-ASCII bytes are present, and query pre-normalization once per `search(...)` call.
/// - Open tabs take precedence over favorites, bookmarks, and history within the active identity.
/// - Exact URL deduplication prevents duplicate Favorite, Bookmark, or History rows when an
///   Open Tab (or higher-priority source) with the same URL already matches.
/// - Strict Space isolation and Private Session boundary: persistent favorites, bookmarks,
///   and history are NEVER included when `activeIdentity.isPrivate == true`.
/// - Disallowed schemes and malformed explicit URLs never generate broken search rows.
public struct CommandSearchEngine: CommandSearching, Sendable {
    public static let maxResultCount = 10

    private struct ActionDefinition: Sendable {
        let id: String
        let actionID: CommandActionID
        let title: String
        let subtitle: String
        let keywords: String
    }

    private struct PreparedQuery: Sendable {
        let isEmpty: Bool
        let folded: String
        let asciiBytes: [UInt8]?
        let characters: [Character]

        init(rawQuery: String) {
            let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                self.isEmpty = true
                self.folded = ""
                self.asciiBytes = []
                self.characters = []
                return
            }

            self.isEmpty = false
            if CommandSearchEngine.isPureASCII(trimmed) {
                let bytes = CommandSearchEngine.lowercasedASCIIBytes(of: trimmed)
                self.asciiBytes = bytes
                let lower = String(decoding: bytes, as: UTF8.self)
                self.folded = lower
                self.characters = Array(lower)
            } else {
                let folded = CommandSearchEngine.foldForMatching(trimmed)
                self.folded = folded
                self.characters = Array(folded)
                if CommandSearchEngine.isPureASCII(folded) {
                    self.asciiBytes = CommandSearchEngine.lowercasedASCIIBytes(of: folded)
                } else {
                    self.asciiBytes = nil
                }
            }
        }
    }

    private static let quickActions: [ActionDefinition] = [
        ActionDefinition(
            id: "cmd-action-new-tab",
            actionID: .newTab,
            title: "New Tab",
            subtitle: "Open a clean Start Page tab (⌘T)",
            keywords: "new tab start page"
        ),
        ActionDefinition(
            id: "cmd-action-new-private-tab",
            actionID: .newPrivateTab,
            title: "New Private Tab",
            subtitle: "Open an isolated private session tab (⇧⌘N)",
            keywords: "private incognito tab session"
        ),
        ActionDefinition(
            id: "cmd-action-toggle-theme",
            actionID: .toggleTheme,
            title: "Toggle Appearance",
            subtitle: "Switch between Light Mode and Dark Mode",
            keywords: "theme appearance dark light mode"
        ),
        ActionDefinition(
            id: "cmd-action-toggle-sidebar",
            actionID: .toggleSidebar,
            title: "Toggle Sidebar",
            subtitle: "Collapse or expand the vertical sidebar (⌘B)",
            keywords: "sidebar collapse expand toggle"
        ),
        ActionDefinition(
            id: "cmd-action-switch-layout",
            actionID: .switchLayout,
            title: "Cycle Tab Architecture",
            subtitle: "Switch between Vertical Sidebar, Compact Top, and Classic Tabs",
            keywords: "layout architecture top bar tabs move"
        ),
        ActionDefinition(
            id: "cmd-action-open-settings",
            actionID: .openSettings,
            title: "Open Settings",
            subtitle: "Customize layout, appearance, and search provider (⌘,)",
            keywords: "settings preferences configuration"
        ),
        ActionDefinition(
            id: "cmd-action-reopen-closed-tab",
            actionID: .reopenClosedTab,
            title: "Reopen Closed Tab",
            subtitle: "Restore the most recently closed normal tab (⇧⌘T)",
            keywords: "reopen closed tab undo restore"
        ),
        ActionDefinition(
            id: "cmd-action-toggle-music-player",
            actionID: .toggleMusicPlayer,
            title: "Toggle Music Player",
            subtitle: "Show or hide frosted Now Playing popover (⇧⌘M)",
            keywords: "music player audio ambient now playing"
        ),
    ]

    private static let wordBoundarySeparators: Set<Character> = [
        " ", "-", "_", "/", ".", ":", "?", "&", "=", "(", "[", "·", "—",
    ]

    private let urlResolver: URLResolving

    public init(urlResolver: URLResolving = URLResolver()) {
        self.urlResolver = urlResolver
    }

    /// Computes a deterministic Unicode-aware fuzzy match score in `0...100`.
    /// - Returns `1.0` for an empty query, `100` for exact match, `85` for prefix match,
    ///   `75` for word-boundary match, `65` for substring match, `10...60` for ordered
    ///   subsequence matches with consecutive-character bonus, and `0` for non-matches.
    public func fuzzyScore(query: String, target: String) -> Double {
        let prepared = PreparedQuery(rawQuery: query)
        return score(preparedQuery: prepared, target: target)
    }

    public func search(
        query: String,
        openTabs: [BrowserTab],
        favorites: [FavoriteSlot],
        bookmarks: [BookmarkRecord],
        history: [HistoryRecord],
        activeIdentity: BrowsingIdentity,
        openInNewTab: Bool,
        searchConfig: SearchProviderConfig
    ) -> [CommandPaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let preparedQuery = PreparedQuery(rawQuery: trimmed)

        var items: [CommandPaletteItem] = []
        items.reserveCapacity(24)

        var seenURLKeys = Set<String>()

        // 1. Direct Navigate / Search row when query is non-empty (skipping rejected inputs).
        if !preparedQuery.isEmpty {
            switch urlResolver.resolve(trimmed, searchConfig: searchConfig) {
            case .navigate(let url):
                let domain = urlResolver.displayDomain(for: url)
                let title = openInNewTab ? "Open \(domain) in New Tab" : "Open \(domain)"
                items.append(
                    CommandPaletteItem(
                        id: "cmd-direct-nav",
                        kind: .navigate,
                        title: title,
                        subtitle: url.absoluteString,
                        url: url.absoluteString,
                        score: 130
                    )
                )

            case .search(let searchQuery, let url):
                let providerName = searchConfig.engine.displayName
                let title = openInNewTab
                    ? "Search \(providerName) for \"\(searchQuery)\" in New Tab"
                    : "Search \(providerName) for \"\(searchQuery)\""
                items.append(
                    CommandPaletteItem(
                        id: "cmd-direct-search",
                        kind: .navigate,
                        title: title,
                        subtitle: url.absoluteString,
                        url: url.absoluteString,
                        score: 120
                    )
                )

            case .rejected, .startPage:
                break
            }
        }

        // 2. Open tabs strictly scoped to `activeIdentity`, with clear precedence boost.
        for tab in openTabs where tab.identity == activeIdentity {
            let urlString = tab.url?.absoluteString ?? ""
            var bestScore: Double
            if preparedQuery.isEmpty {
                bestScore = 1.0
            } else {
                let titleScore = score(preparedQuery: preparedQuery, target: tab.title)
                let urlScore = urlString.isEmpty ? 0 : score(preparedQuery: preparedQuery, target: urlString)
                bestScore = max(titleScore, urlScore)
                if urlScore > 0, bestScore < 100, let tabURL = tab.url {
                    let domain = urlResolver.displayDomain(for: tabURL)
                    bestScore = max(bestScore, score(preparedQuery: preparedQuery, target: domain))
                }
            }

            if preparedQuery.isEmpty || bestScore > 0 {
                let subtitle: String
                if let tabURL = tab.url {
                    let display = urlResolver.displayURLString(for: tabURL)
                    subtitle = openInNewTab ? "Switch to open tab · \(display)" : display
                    seenURLKeys.insert(Self.canonicalURLKey(tabURL.absoluteString))
                } else {
                    subtitle = "Start Page"
                }

                items.append(
                    CommandPaletteItem(
                        id: "cmd-tab-\(tab.id.uuidString)",
                        kind: .openTab,
                        title: tab.title,
                        subtitle: subtitle,
                        url: tab.url?.absoluteString,
                        tabID: tab.id,
                        score: preparedQuery.isEmpty ? 70.0 : bestScore + 25.0
                    )
                )
            }
        }

        // 3. Persistent favorites, bookmarks, and history ONLY for normal Spaces (never private sessions).
        if case .space(let activeSpaceID) = activeIdentity {
            // 3a. Favorites (skip empty slots, deduplicate against matched open tabs).
            for slot in favorites where slot.spaceID == activeSpaceID && !slot.isEmpty {
                guard let rawURL = slot.url?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawURL.isEmpty
                else {
                    continue
                }

                let trimmedSlotTitle = slot.title.trimmingCharacters(in: .whitespacesAndNewlines)
                var bestScore: Double
                if preparedQuery.isEmpty {
                    bestScore = 1.0
                } else {
                    let titleScore = trimmedSlotTitle.isEmpty ? 0 : score(preparedQuery: preparedQuery, target: trimmedSlotTitle)
                    let urlScore = score(preparedQuery: preparedQuery, target: rawURL)
                    bestScore = max(titleScore, urlScore)
                }

                if preparedQuery.isEmpty || bestScore > 0 {
                    let key = Self.canonicalURLKey(rawURL)
                    guard seenURLKeys.insert(key).inserted else { continue }
                    let domain = Self.fastDisplayDomain(for: rawURL, resolver: urlResolver)
                    let displayTitle = trimmedSlotTitle.isEmpty ? domain : trimmedSlotTitle
                    if !preparedQuery.isEmpty, bestScore < 100 {
                        bestScore = max(bestScore, score(preparedQuery: preparedQuery, target: domain))
                    }
                    let subtitle = openInNewTab ? "Open in New Tab · \(domain)" : domain
                    items.append(
                        CommandPaletteItem(
                            id: "cmd-fav-\(slot.id)",
                            kind: .favorite,
                            title: displayTitle,
                            subtitle: subtitle,
                            url: rawURL,
                            score: preparedQuery.isEmpty ? 45.0 : bestScore + 8.0
                        )
                    )
                }
            }

            // 3b. Bookmarks (scoped to active Space, deduplicated against open tabs & favorites).
            for bookmark in bookmarks where bookmark.spaceID == activeSpaceID {
                var bestScore: Double
                if preparedQuery.isEmpty {
                    bestScore = 1.0
                } else {
                    let titleScore = score(preparedQuery: preparedQuery, target: bookmark.title)
                    let urlScore = titleScore < 100 ? score(preparedQuery: preparedQuery, target: bookmark.url) : 0
                    bestScore = max(titleScore, urlScore)
                }

                if preparedQuery.isEmpty || bestScore > 0 {
                    let key = Self.canonicalURLKey(bookmark.url)
                    guard seenURLKeys.insert(key).inserted else { continue }
                    let domain = Self.fastDisplayDomain(for: bookmark.url, resolver: urlResolver)
                    if !preparedQuery.isEmpty, bestScore < 100 {
                        bestScore = max(bestScore, score(preparedQuery: preparedQuery, target: domain))
                    }
                    let subtitle = openInNewTab ? "Open in New Tab · \(domain)" : domain
                    let stableSuffix = bookmark.id.map(String.init) ?? key
                    items.append(
                        CommandPaletteItem(
                            id: "cmd-bookmark-\(stableSuffix)",
                            kind: .bookmark,
                            title: bookmark.title,
                            subtitle: subtitle,
                            url: bookmark.url,
                            score: preparedQuery.isEmpty ? 35.0 : bestScore + 4.0
                        )
                    )
                }
            }

            // 3c. History (scoped to active Space, deduplicated against open tabs, favorites & bookmarks).
            for entry in history where entry.spaceID == activeSpaceID {
                var bestScore: Double
                if preparedQuery.isEmpty {
                    bestScore = 1.0
                } else {
                    let titleScore = score(preparedQuery: preparedQuery, target: entry.title)
                    let urlScore = titleScore < 100 ? score(preparedQuery: preparedQuery, target: entry.url) : 0
                    bestScore = max(titleScore, urlScore)
                }

                if preparedQuery.isEmpty || bestScore > 0 {
                    let key = Self.canonicalURLKey(entry.url)
                    guard seenURLKeys.insert(key).inserted else { continue }
                    let domain = Self.fastDisplayDomain(for: entry.url, resolver: urlResolver)
                    if !preparedQuery.isEmpty, bestScore < 100 {
                        bestScore = max(bestScore, score(preparedQuery: preparedQuery, target: domain))
                    }
                    let subtitle = openInNewTab ? "Open in New Tab · \(domain)" : domain
                    let stableSuffix = entry.id.map(String.init) ?? key
                    items.append(
                        CommandPaletteItem(
                            id: "cmd-history-\(stableSuffix)",
                            kind: .history,
                            title: entry.title,
                            subtitle: subtitle,
                            url: entry.url,
                            score: preparedQuery.isEmpty ? 25.0 : bestScore
                        )
                    )
                }
            }
        }

        // 4. Quick Browser Actions.
        for action in Self.quickActions {
            let bestScore: Double
            if preparedQuery.isEmpty {
                bestScore = 1.0
            } else {
                bestScore = max(
                    score(preparedQuery: preparedQuery, target: action.title),
                    score(preparedQuery: preparedQuery, target: action.subtitle),
                    score(preparedQuery: preparedQuery, target: action.keywords) * 0.9
                )
            }

            if preparedQuery.isEmpty || bestScore > 0 {
                items.append(
                    CommandPaletteItem(
                        id: action.id,
                        kind: .action,
                        title: action.title,
                        subtitle: action.subtitle,
                        actionID: action.actionID,
                        score: preparedQuery.isEmpty ? 15.0 : max(1.0, bestScore - 5.0)
                    )
                )
            }
        }

        // 5. Deterministic sort: score desc -> kind priority -> title asc -> id asc, capped at top 10.
        items.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            let lhsPriority = Self.kindPriority(lhs.kind)
            let rhsPriority = Self.kindPriority(rhs.kind)
            if lhsPriority != rhsPriority {
                return lhsPriority < rhsPriority
            }
            let titleOrder = Self.compareTitles(lhs.title, rhs.title)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        if items.count > Self.maxResultCount {
            return Array(items.prefix(Self.maxResultCount))
        }
        return items
    }

    // MARK: - Fast ASCII + Unicode Matching Engine

    private func score(preparedQuery: PreparedQuery, target: String) -> Double {
        if preparedQuery.isEmpty {
            return 1.0
        }
        guard !target.isEmpty else {
            return 0
        }

        // Fast zero-allocation UTF-8 path when both folded query and target are ASCII.
        if let queryASCII = preparedQuery.asciiBytes {
            if Self.isPureASCII(target) {
                return Self.scoreASCII(queryBytes: queryASCII, target: target)
            }
            // Fast Latin-1 / punctuation UTF-8 fold avoids ICU overhead for common Western titles
            // (e.g. "Café", "Title — Subtitle"), falling back to full ICU folding for all other Unicode.
            if let foldedBytes = Self.fastFoldLatin1ToASCIIBytes(target) {
                return Self.scoreASCIIBytes(queryBytes: queryASCII, targetBytes: foldedBytes)
            }
            let foldedTarget = Self.foldForMatching(target)
            guard !foldedTarget.isEmpty else { return 0 }
            if Self.isPureASCII(foldedTarget) {
                return Self.scoreASCII(queryBytes: queryASCII, target: foldedTarget)
            }
            return Self.scoreUnicode(
                foldedQuery: preparedQuery.folded,
                queryChars: preparedQuery.characters,
                foldedTarget: foldedTarget
            )
        }

        // Non-ASCII query (e.g. CJK, emoji): fold target and run Unicode character matcher.
        let foldedTarget = Self.foldForMatching(target)
        guard !foldedTarget.isEmpty else { return 0 }
        return Self.scoreUnicode(
            foldedQuery: preparedQuery.folded,
            queryChars: preparedQuery.characters,
            foldedTarget: foldedTarget
        )
    }

    private static func scoreASCII(queryBytes: [UInt8], target: String) -> Double {
        var mutableTarget = target
        return mutableTarget.withUTF8 { targetBuffer in
            scoreASCIIBuffer(queryBytes: queryBytes, targetBuffer: targetBuffer)
        }
    }

    private static func scoreASCIIBytes(queryBytes: [UInt8], targetBytes: [UInt8]) -> Double {
        targetBytes.withUnsafeBufferPointer { targetBuffer in
            scoreASCIIBuffer(queryBytes: queryBytes, targetBuffer: targetBuffer)
        }
    }

    private static func scoreASCIIBuffer(
        queryBytes: [UInt8],
        targetBuffer: UnsafeBufferPointer<UInt8>
    ) -> Double {
            let qCount = queryBytes.count
            let tCount = targetBuffer.count
            guard qCount > 0, qCount <= tCount else {
                return 0
            }

            // 1. Exact or prefix match check at offset 0.
            var prefixMatches = true
            var idx = 0
            while idx < qCount {
                if asciiLower(targetBuffer[idx]) != queryBytes[idx] {
                    prefixMatches = false
                    break
                }
                idx &+= 1
            }
            if prefixMatches {
                return qCount == tCount ? 100.0 : 85.0
            }
            if qCount == tCount {
                return 0
            }

            // 2. Single linear scan for word-boundary match (75) or substring match (65).
            let firstQueryByte = queryBytes[0]
            let lastStart = tCount &- qCount
            var foundSubstring = false
            var start = 1
            while start <= lastStart {
                if asciiLower(targetBuffer[start]) == firstQueryByte {
                    var matched = true
                    var offset = 1
                    while offset < qCount {
                        if asciiLower(targetBuffer[start &+ offset]) != queryBytes[offset] {
                            matched = false
                            break
                        }
                        offset &+= 1
                    }
                    if matched {
                        if isASCIISeparator(targetBuffer[start &- 1]) {
                            return 75.0
                        }
                        foundSubstring = true
                    }
                }
                start &+= 1
            }
            if foundSubstring {
                return 65.0
            }

            // 3. Ordered subsequence scan with consecutive-character & word-boundary bonuses.
            var qIdx = 0
            var consecutive = 0
            var rawScore = 0.0
            var tIdx = 0
            while tIdx < tCount && qIdx < qCount {
                if asciiLower(targetBuffer[tIdx]) == queryBytes[qIdx] {
                    let atBoundary = tIdx == 0 || isASCIISeparator(targetBuffer[tIdx &- 1])
                    qIdx &+= 1
                    consecutive &+= 1
                    rawScore += 6.0 + Double(min(consecutive * 3, 18)) + (atBoundary ? 4.0 : 0.0)
                } else {
                    consecutive = 0
                }
                tIdx &+= 1
            }

            guard qIdx == qCount else {
                return 0
            }

            let maxTheoretical = Double(qCount) * 28.0
            let normalizedRatio = maxTheoretical > 0 ? min(1.0, rawScore / maxTheoretical) : 0
            return 10.0 + normalizedRatio * 50.0
    }

    private static func scoreUnicode(
        foldedQuery: String,
        queryChars: [Character],
        foldedTarget: String
    ) -> Double {
        if foldedTarget == foldedQuery {
            return 100
        }
        if foldedTarget.hasPrefix(foldedQuery) {
            return 85
        }
        if matchesAtWordBoundary(query: foldedQuery, in: foldedTarget) {
            return 75
        }
        if foldedTarget.contains(foldedQuery) {
            return 65
        }

        let targetChars = Array(foldedTarget)
        guard queryChars.count <= targetChars.count else {
            return 0
        }

        var queryIndex = 0
        var consecutive = 0
        var rawScore = 0.0

        for targetIndex in targetChars.indices {
            guard queryIndex < queryChars.count else { break }
            if targetChars[targetIndex] == queryChars[queryIndex] {
                let atBoundary = targetIndex == 0
                    || wordBoundarySeparators.contains(targetChars[targetIndex - 1])
                queryIndex += 1
                consecutive += 1
                rawScore += 6.0 + Double(min(consecutive * 3, 18)) + (atBoundary ? 4.0 : 0.0)
            } else {
                consecutive = 0
            }
        }

        guard queryIndex == queryChars.count else {
            return 0
        }

        let maxTheoretical = Double(queryChars.count) * 28.0
        let normalizedRatio = maxTheoretical > 0 ? min(1.0, rawScore / maxTheoretical) : 0
        return 10.0 + normalizedRatio * 50.0
    }

    // MARK: - Helpers

    @inline(__always)
    private static func isPureASCII(_ text: String) -> Bool {
        var copy = text
        return copy.withUTF8 { buffer in
            var idx = 0
            let count = buffer.count
            while idx < count {
                if buffer[idx] >= 0x80 {
                    return false
                }
                idx &+= 1
            }
            return true
        }
    }

    @inline(__always)
    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 65 && byte <= 90) ? (byte &+ 32) : byte
    }

    private static func lowercasedASCIIBytes(of text: String) -> [UInt8] {
        var copy = text
        return copy.withUTF8 { buffer in
            var result = [UInt8]()
            result.reserveCapacity(buffer.count)
            var idx = 0
            let count = buffer.count
            while idx < count {
                result.append(asciiLower(buffer[idx]))
                idx &+= 1
            }
            return result
        }
    }

    @inline(__always)
    private static func isASCIISeparator(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x20, 0x2D, 0x5F, 0x2F, 0x2E, 0x3A, 0x3F, 0x26, 0x3D, 0x28, 0x5B:
            return true
        default:
            return false
        }
    }

    private static func foldForMatching(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Fast UTF-8 folding for ASCII + precomposed Latin-1 accented letters + common separators (`—`, `–`, `·`).
    /// Returns `nil` for any other Unicode sequence (combining marks, CJK, Cyrillic, emoji, etc.) so callers
    /// fall back to Foundation's full Unicode `folding(options: [.caseInsensitive, .diacriticInsensitive])`.
    private static func fastFoldLatin1ToASCIIBytes(_ text: String) -> [UInt8]? {
        var copy = text
        return copy.withUTF8 { buf in
            let count = buf.count
            var out = [UInt8]()
            out.reserveCapacity(count)
            var i = 0
            while i < count {
                let b0 = buf[i]
                if b0 < 0x80 {
                    out.append(asciiLower(b0))
                    i &+= 1
                } else if b0 == 0xC3, i &+ 1 < count {
                    let b1 = buf[i &+ 1]
                    switch b1 {
                    case 0x80...0x85, 0xA0...0xA5: out.append(0x61) // a
                    case 0x87, 0xA7: out.append(0x63) // c
                    case 0x88...0x8B, 0xA8...0xAB: out.append(0x65) // e
                    case 0x8C...0x8F, 0xAC...0xAF: out.append(0x69) // i
                    case 0x91, 0xB1: out.append(0x6E) // n
                    case 0x92...0x96, 0x98, 0xB2...0xB6, 0xB8: out.append(0x6F) // o
                    case 0x99...0x9C, 0xB9...0xBC: out.append(0x75) // u
                    case 0x9D, 0xBD, 0xBF: out.append(0x79) // y
                    default: return nil
                    }
                    i &+= 2
                } else if b0 == 0xC2, i &+ 1 < count, buf[i &+ 1] == 0xB7 {
                    // Middle dot `·` -> separator
                    out.append(0x20)
                    i &+= 2
                } else if b0 == 0xE2, i &+ 2 < count, buf[i &+ 1] == 0x80,
                          buf[i &+ 2] == 0x93 || buf[i &+ 2] == 0x94
                {
                    // En-dash `–` / Em-dash `—` -> separator `-`
                    out.append(0x2D)
                    i &+= 3
                } else {
                    return nil
                }
            }
            return out
        }
    }

    private static func matchesAtWordBoundary(query: String, in target: String) -> Bool {
        var searchStart = target.startIndex
        while searchStart < target.endIndex,
              let range = target.range(of: query, range: searchStart..<target.endIndex)
        {
            if range.lowerBound == target.startIndex {
                return true
            }
            let precedingIndex = target.index(before: range.lowerBound)
            if wordBoundarySeparators.contains(target[precedingIndex]) {
                return true
            }
            searchStart = target.index(after: range.lowerBound)
        }
        return false
    }

    private static func canonicalURLKey(_ rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isPureASCII(trimmed), let schemeSep = trimmed.range(of: "://") else {
            guard var components = URLComponents(string: trimmed) else {
                return trimmed
            }
            if let scheme = components.scheme {
                components.scheme = scheme.lowercased()
            }
            if let host = components.host {
                components.host = host.lowercased()
            }
            if components.path == "/" {
                components.path = ""
            }
            return components.string ?? trimmed
        }

        let afterScheme = trimmed[schemeSep.upperBound...]
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" })
            ?? afterScheme.endIndex
        let schemePart = trimmed[..<schemeSep.lowerBound].lowercased()
        let authorityPart = afterScheme[..<authorityEnd].lowercased()
        let tail = afterScheme[authorityEnd...]
        if tail == "/" {
            return "\(schemePart)://\(authorityPart)"
        }
        return "\(schemePart)://\(authorityPart)\(tail)"
    }

    private static func fastDisplayDomain(for rawURL: String, resolver: URLResolving) -> String {
        guard isPureASCII(rawURL), let schemeSep = rawURL.range(of: "://") else {
            return URL(string: rawURL).map { resolver.displayDomain(for: $0) } ?? rawURL
        }
        let scheme = rawURL[..<schemeSep.lowerBound].lowercased()
        let afterScheme = rawURL[schemeSep.upperBound...]
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" })
            ?? afterScheme.endIndex
        var authority = String(afterScheme[..<authorityEnd])
        guard !authority.isEmpty, !authority.contains("[") else {
            return URL(string: rawURL).map { resolver.displayDomain(for: $0) } ?? rawURL
        }

        if let colon = authority.firstIndex(of: ":") {
            let portPart = authority[authority.index(after: colon)...]
            if (scheme == "http" && portPart == "80") || (scheme == "https" && portPart == "443") {
                authority = String(authority[..<colon])
            }
        }
        if authority.lowercased().hasPrefix("www.") {
            let stripped = String(authority.dropFirst(4))
            if stripped.contains(".") {
                authority = stripped
            }
        }
        return authority
    }

    private static func compareTitles(_ lhs: String, _ rhs: String) -> ComparisonResult {
        guard isPureASCII(lhs), isPureASCII(rhs) else {
            return lhs.localizedCaseInsensitiveCompare(rhs)
        }
        var a = lhs
        var b = rhs
        return a.withUTF8 { aBuf in
            b.withUTF8 { bBuf in
                let count = min(aBuf.count, bBuf.count)
                var i = 0
                while i < count {
                    let ca = asciiLower(aBuf[i])
                    let cb = asciiLower(bBuf[i])
                    if ca != cb {
                        return ca < cb ? .orderedAscending : .orderedDescending
                    }
                    i &+= 1
                }
                if aBuf.count == bBuf.count { return .orderedSame }
                return aBuf.count < bBuf.count ? .orderedAscending : .orderedDescending
            }
        }
    }

    private static func kindPriority(_ kind: CommandResultKind) -> Int {
        switch kind {
        case .navigate: return 0
        case .openTab: return 1
        case .favorite: return 2
        case .bookmark: return 3
        case .history: return 4
        case .action: return 5
        }
    }
}
