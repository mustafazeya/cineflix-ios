import Foundation

// MARK: - Streaming providers

/// A streaming service TMDB knows in a region (`GET /watch/providers/{movie|tv}?watch_region=`).
nonisolated struct ProviderInfo: Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    var logoPath: String?
    var priority: Int = 0
}

/// Which services come first, and which get rows. The groups are in order; the second id of a group stands in for the first only when the
/// region does not list it: Prime Video is 119 (9 is "Amazon Video", rent and buy), Max is 1899 (384 is the older HBO Max).
nonisolated enum StreamingProviders {
    static let preferred: [[Int]] = [[8], [119, 9], [337], [350], [1899, 384], [15], [531], [386]]

    /// The services to make rows for, in the preferred order, one per name, at most `limit`.
    static func pick(from all: [ProviderInfo], limit: Int = 5) -> [ProviderInfo] {
        var out: [ProviderInfo] = []
        var names = Set<String>()
        for group in preferred {
            guard out.count < limit, let p = group.lazy.compactMap({ id in all.first { $0.id == id } }).first,
                  names.insert(p.name.lowercased()).inserted else { continue }
            out.append(p)
        }
        return out
    }

    /// The tiles of the Streaming page: the preferred services in order, then the rest by display priority, at most `limit`. A stand-in id
    /// that lost to its first choice (Amazon Video 9 next to Prime Video 119) is left out.
    static func tiles(from all: [ProviderInfo], limit: Int = 30) -> [ProviderInfo] {
        let sorted = sortedForFilter(all)
        var out: [ProviderInfo] = []
        var names = Set<String>()
        var skipped = Set<Int>()
        for group in preferred {
            guard let p = group.lazy.compactMap({ id in sorted.first { $0.id == id } }).first else { continue }
            skipped.formUnion(group)
            if names.insert(p.name.lowercased()).inserted { out.append(p) }
        }
        for p in sorted where !skipped.contains(p.id) && names.insert(p.name.lowercased()).inserted { out.append(p) }
        return Array(out.prefix(limit))
    }

    /// The services a search text stands for: the text and a service name contain one another (ignoring case), and a few short names
    /// people type for them (prime, amazon, hbo, max).
    static func matching(_ query: String, in tiles: [ProviderInfo]) -> [ProviderInfo] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard q.count >= 3 else { return [] }
        let aliases: [String: [Int]] = ["prime": [119, 9], "amazon": [119, 9], "hbo": [1899, 384], "max": [1899, 384]]
        let aliased = Set(aliases.filter { q == $0.key || q.hasPrefix($0.key + " ") }.flatMap(\.value))
        return tiles.filter { p in
            let name = p.name.lowercased()
            return name.contains(q) || (name.count >= 4 && q.contains(name)) || aliased.contains(p.id)
        }
    }

    /// Every service of the region, for the "Streaming on" filter: by display priority, then name.
    static func sortedForFilter(_ all: [ProviderInfo]) -> [ProviderInfo] {
        var seen = Set<Int>()
        return all.filter { seen.insert($0.id).inserted }.sorted { $0.priority != $1.priority ? $0.priority < $1.priority : $0.name < $1.name }
    }
}

/// `GET /watch/providers/{type}`.
nonisolated struct ProviderListPayload: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        let providerId: Int
        let providerName: String
        let logoPath: String?
        let displayPriority: Int?
    }
    let results: [Item]

    var providers: [ProviderInfo] {
        results.map { ProviderInfo(id: $0.providerId, name: $0.providerName, logoPath: $0.logoPath, priority: $0.displayPriority ?? 999) }
    }
}

// MARK: - Rows

/// The discover parameters of the catalog rows (the TV app builds the same ones).
nonisolated enum CatalogParams {
    /// Subscription, free and ad-supported only: renting and buying are not streaming.
    static let streamingTypes = "flatrate|free|ads"

    static func popularOn(_ providerID: Int, region: String) -> [String: String] {
        ["with_watch_providers": String(providerID), "watch_region": region, "with_watch_monetization_types": streamingTypes,
         "sort_by": "popularity.desc", "vote_count.gte": "50"]
    }

    static func keyword(_ id: Int, tv: Bool) -> [String: String] {
        ["with_keywords": String(id), "sort_by": "popularity.desc", "vote_count.gte": tv ? "50" : "100"]
    }

    static func criticallyAcclaimed(tv: Bool) -> [String: String] {
        ["vote_average.gte": "8", "vote_count.gte": tv ? "1000" : "5000", "sort_by": "vote_average.desc"]
    }

    static let fanFavourites = ["sort_by": "vote_count.desc", "vote_average.gte": "7"]

    static let hiddenGems = ["vote_average.gte": "7.5", "vote_count.gte": "300", "vote_count.lte": "2500", "sort_by": "vote_average.desc"]

    static func decade(_ d: Decade, tv: Bool) -> [String: String] {
        let key = tv ? "first_air_date" : "primary_release_date"
        return ["\(key).gte": "\(d.start)-01-01", "\(key).lte": "\(d.start + 9)-12-31", "sort_by": "popularity.desc", "vote_count.gte": tv ? "200" : "500"]
    }

    /// TV "Top 10 in <country>": what is popular on the region's subscription services.
    static func topTenTV(region: String) -> [String: String] {
        ["watch_region": region, "with_watch_monetization_types": "flatrate", "sort_by": "popularity.desc"]
    }

    static func people(_ id: Int) -> [String: String] {
        ["with_people": String(id), "sort_by": "popularity.desc", "vote_count.gte": "100"]
    }

    /// The "Streaming on" filter of Browse.
    static func streamingOn(_ providerID: Int, region: String) -> [String: String] {
        ["with_watch_providers": String(providerID), "watch_region": region, "with_watch_monetization_types": streamingTypes]
    }
}

nonisolated struct Decade: Hashable, Sendable {
    let title: String
    let start: Int

    static let all = [Decade(title: "The 2010s", start: 2010), Decade(title: "The 2000s", start: 2000), Decade(title: "The 90s", start: 1990),
                      Decade(title: "The 80s", start: 1980), Decade(title: "The 70s", start: 1970)]
}

/// Rows named after a TMDB keyword. The id is looked up when needed.
nonisolated struct MoodRow: Hashable, Sendable {
    let title: String
    let query: String

    static let all = [MoodRow(title: "Time Travel", query: "time travel"), MoodRow(title: "Heist", query: "heist"),
                      MoodRow(title: "Based on a True Story", query: "based on true story"), MoodRow(title: "Feel-Good", query: "feel-good"),
                      MoodRow(title: "Dystopian Future", query: "dystopia"), MoodRow(title: "Mind-Bending", query: "mind-bending"),
                      MoodRow(title: "Revenge", query: "revenge"), MoodRow(title: "Survival", query: "survival"),
                      MoodRow(title: "Coming of Age", query: "coming of age"), MoodRow(title: "Whodunit", query: "whodunit")]

    /// The two Home shows.
    static let home = [all[0], all[2]]
}

nonisolated enum Top10Label {
    /// "Top 10 in United States" from the region code (the code itself when the system does not know it).
    static func title(region: String, locale: Locale = .current) -> String {
        let code = region.isEmpty ? "US" : region.uppercased()
        return "Top 10 in " + (locale.localizedString(forRegionCode: code) ?? code)
    }
}

// MARK: - Keyword ids

/// Keyword ids found by name, kept for 30 days so a row does not search again every time.
nonisolated struct KeywordCache: @unchecked Sendable {
    static let lifetime: TimeInterval = 30 * 24 * 3600
    private let defaults: UserDefaults
    private let key = "cf.keywordIDs"

    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    private var all: [String: [Double]] { (defaults.dictionary(forKey: key) as? [String: [Double]]) ?? [:] }

    func id(for query: String, now: Date = Date()) -> Int? {
        guard let entry = all[query.lowercased()], entry.count == 2, now.timeIntervalSince1970 - entry[1] < Self.lifetime else { return nil }
        return Int(entry[0])
    }

    func store(_ id: Int, for query: String, now: Date = Date()) {
        var map = all
        map[query.lowercased()] = [Double(id), now.timeIntervalSince1970]
        defaults.set(map, forKey: key)
    }

    /// The first result named exactly like the query (ignoring case), else the first result (unless `exactOnly`).
    static func choose(_ results: [(id: Int, name: String)], query: String, exactOnly: Bool = false) -> Int? {
        let exact = results.first { $0.name.caseInsensitiveCompare(query) == .orderedSame }
        return (exactOnly ? exact : (exact ?? results.first))?.id
    }

    /// From the cache, else through `search` (which is asked once, and only when nothing fresh is kept). nil when nothing is found.
    func resolve(_ query: String, now: Date = Date(), exactOnly: Bool = false, search: (String) async -> [(id: Int, name: String)]) async -> Int? {
        if let cached = id(for: query, now: now) { return cached }
        guard let found = Self.choose(await search(query), query: query, exactOnly: exactOnly) else { return nil }
        store(found, for: query, now: now)
        return found
    }
}

nonisolated struct KeywordSearchPayload: Decodable, Sendable {
    struct Item: Decodable, Sendable { let id: Int; let name: String }
    let results: [Item]
}

// MARK: - "Because you liked ..."

/// A person a title is known for: its director (a series' creator) or one of its top-billed actors.
nonisolated struct Lead: Hashable, Sendable {
    let id: Int
    let name: String
    var isDirector = false
}

nonisolated struct RankedPerson: Sendable, Equatable {
    let lead: Lead
    /// Indexes (in the list given, most recent first) of the titles the person is in.
    let titles: [Int]
}

nonisolated enum PersonRanking {
    /// Who a "Because you liked ..." row can be about. `titles` are the liked, watched or finished titles, most recent first, each with its
    /// director/creator first and then its top-billed actors. People in at least two titles come first (the most titles first, then the
    /// most recent). After them come the most recent title's director and lead actor, then those of older titles. People in `excluded`
    /// are never listed.
    static func rank(_ titles: [[Lead]], excluded: Set<Int> = []) -> [RankedPerson] {
        var where_: [Int: [Int]] = [:]
        var info: [Int: Lead] = [:]
        var firstSeen: [Int] = []
        for (i, leads) in titles.enumerated() {
            for l in leads where !excluded.contains(l.id) {
                if where_[l.id]?.contains(i) == true { continue }
                if info[l.id] == nil { info[l.id] = l; firstSeen.append(l.id) }
                where_[l.id, default: []].append(i)
            }
        }
        var out: [RankedPerson] = []
        var used = Set<Int>()
        func add(_ id: Int) {
            guard used.insert(id).inserted, let lead = info[id] else { return }
            out.append(RankedPerson(lead: lead, titles: where_[id] ?? []))
        }
        let repeated = firstSeen.filter { (where_[$0]?.count ?? 0) >= 2 }
        for id in repeated.sorted(by: { a, b in
            let ca = where_[a]!.count, cb = where_[b]!.count
            if ca != cb { return ca > cb }
            if where_[a]![0] != where_[b]![0] { return where_[a]![0] < where_[b]![0] }
            return firstSeen.firstIndex(of: a)! < firstSeen.firstIndex(of: b)!
        }) { add(id) }
        for leads in titles {
            let usable = leads.filter { !excluded.contains($0.id) }
            if let d = usable.first(where: \.isDirector) { add(d.id) }
            if let a = usable.first(where: { !$0.isDirector }) { add(a.id) }
        }
        return out
    }
}
