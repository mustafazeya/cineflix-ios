import Foundation

/// The rules that keep adult and softcore titles out of every profile (the TV app has the same ones). TMDB flags hardcore titles as
/// `adult`, but erotic films are often not flagged, so titles are also judged by their keywords.
nonisolated enum AdultContent {
    /// Keyword names that mark a title as erotic. They are looked up by name for their TMDB ids.
    static let keywordNames = ["softcore", "erotic movie", "erotica", "sexploitation", "softcore porn", "erotic thriller", "erotic drama", "gay softcore"]

    /// True when one of a title's keyword names is an erotic one (ignoring case).
    static func isErotic(_ names: [String]) -> Bool {
        let wanted = Set(keywordNames)
        return names.contains { wanted.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }
    }

    private static let titlePattern = try! NSRegularExpression(pattern: #"\b(erotic|erotica|softcore|hentai|porn|porno|pornstar|xxx|milf|milfs|milfed|nympho|gangbang|bdsm|blowjob|creampie)\b"#, options: .caseInsensitive)

    /// A little-known title (under 1000 votes) whose title or original title has an erotic word in it.
    static func titleLooksErotic(_ titles: [String?], voteCount: Int?) -> Bool {
        guard (voteCount ?? 0) < 1000 else { return false }
        return titles.contains { t in
            guard let t, !t.isEmpty else { return false }
            return titlePattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
        }
    }

    /// A title that must not be shown: flagged adult by TMDB (when that is known) or named like an erotic one.
    static func hides(_ item: MediaItem, keywordNames: [String] = []) -> Bool {
        blocks(adult: item.adult, titles: [item.title, item.originalTitle], voteCount: item.voteCount, keywordNames: keywordNames)
    }

    /// The items that may be shown, in order. Used on saved lists, which are only hidden from view, never changed.
    static func visible(_ items: [MediaItem]) -> [MediaItem] { items.filter { !hides($0) } }

    /// The one rule for "this title must not be shown", used by the title page and by every list check: flagged adult by TMDB, named like
    /// an erotic title, or has an erotic keyword.
    static func blocks(adult: Bool?, titles: [String?], voteCount: Int?, keywordNames names: [String]) -> Bool {
        adult == true || titleLooksErotic(titles, voteCount: voteCount) || isErotic(names)
    }

    /// The query of every TMDB request: the language when none is set, and never adult results.
    static func requestQuery(_ query: [String: String], language: String) -> [String: String] {
        var q = query
        if q["language"] == nil { q["language"] = language }
        q["include_adult"] = "false"
        return q
    }

    /// The query of a discover request: `without_keywords` lists the erotic keyword ids (a bar means "any of these") when they are known.
    static func discoverQuery(_ query: [String: String], keywordIDs: [Int]) -> [String: String] {
        var q = query
        q["include_adult"] = "false"
        let ids = Set(keywordIDs).sorted().map(String.init)
        if !ids.isEmpty { q["without_keywords"] = ids.joined(separator: "|") }
        return q
    }
}

/// `GET /movie/{id}/keywords` (a `keywords` list) and `GET /tv/{id}/keywords` (a `results` list), also appended to a title's details.
nonisolated struct KeywordListPayload: Decodable, Sendable {
    struct Item: Decodable, Sendable { let name: String }
    let keywords: [Item]?
    let results: [Item]?

    var names: [String] { (keywords ?? results ?? []).map(\.name) }
}
