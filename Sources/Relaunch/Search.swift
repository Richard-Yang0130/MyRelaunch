import Foundation

/// Ranks apps for the search field. Beyond Launchpad's prefix match it also
/// accepts word prefixes ("settings"), initials ("vsc") and subsequences, and
/// ignores case and diacritics.
enum Search {
    /// Folded names and token-derived forms are built once per committed
    /// catalog snapshot. The model stores the ranked result for the current
    /// query, so SwiftUI body evaluation never ranks the catalog again.
    struct Index {
        private let entries: [SearchEntry]

        init(_ apps: [AppInfo]) {
            entries = apps.map { app in
                let foldedName = Search.fold(app.name)
                let words = Search.words(in: foldedName)
                return SearchEntry(
                    app: app,
                    foldedName: foldedName,
                    nameCount: foldedName.count,
                    words: words,
                    initials: String(words.compactMap(\.first))
                )
            }
        }

        func rank(_ query: String) -> [AppInfo] {
            Search.rank(query, foldedEntries: entries)
        }
    }

    static func rank(_ query: String, in apps: [AppInfo]) -> [AppInfo] {
        Index(apps).rank(query)
    }

    private static func rank(
        _ query: String,
        foldedEntries: [SearchEntry]
    ) -> [AppInfo] {
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return [] }
        var scored: [(app: AppInfo, score: Int)] = []
        for entry in foldedEntries {
            if let s = score(q, entry) {
                scored.append((entry.app, s))
            }
        }
        scored.sort { l, r in
            if l.score != r.score { return l.score > r.score }
            if l.app.name != r.app.name {
                return l.app.name.localizedStandardCompare(r.app.name) == .orderedAscending
            }
            return l.app.id < r.app.id
        }
        return scored.map(\.app)
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func words(in name: String) -> [Substring] {
        name.split { !$0.isLetter && !$0.isNumber }
    }

    static func score(_ q: String, _ name: String) -> Int? {
        let words = words(in: name)
        return score(
            q,
            name: name,
            nameCount: name.count,
            words: words,
            initials: String(words.compactMap(\.first))
        )
    }

    private static func score(_ q: String, _ entry: SearchEntry) -> Int? {
        score(
            q,
            name: entry.foldedName,
            nameCount: entry.nameCount,
            words: entry.words,
            initials: entry.initials
        )
    }

    private static func score(
        _ q: String,
        name: String,
        nameCount: Int,
        words: [Substring],
        initials: String
    ) -> Int? {
        if name.hasPrefix(q) { return 1000 - nameCount }
        if words.contains(where: { $0.hasPrefix(q) }) { return 800 - nameCount }
        if name.contains(q) { return 600 - nameCount }
        if initials.hasPrefix(q) { return 500 - nameCount }

        // Loose subsequence matches only once the query is specific enough.
        guard q.count >= 3 else { return nil }
        var it = name.makeIterator()
        for ch in q {
            var found = false
            while let c = it.next() { if c == ch { found = true; break } }
            if !found { return nil }
        }
        return 200 - nameCount
    }
}

private struct SearchEntry {
    let app: AppInfo
    let foldedName: String
    let nameCount: Int
    let words: [Substring]
    let initials: String
}
