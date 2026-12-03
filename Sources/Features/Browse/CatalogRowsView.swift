import SwiftUI

/// Rows built from TMDB discover queries (the same ones the TV app has). They load when they come near the screen, so opening the view
/// does not send them all at once.
struct DiscoverRow: View {
    let title: String
    let type: MediaType
    let params: [String: String]
    var style: RowStyle = .poster
    @Environment(AppSettings.self) private var settings

    var body: some View {
        LoadingRow(title: title, style: style) { try await settings.tmdb.discover(type, params).items }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("row-\(title)")
    }
}

/// A row named after a TMDB keyword. The keyword id is looked up first (and kept for 30 days); a name TMDB does not know drops the row.
struct MoodRowView: View {
    let mood: MoodRow
    let type: MediaType
    var style: RowStyle = .poster
    @Environment(AppSettings.self) private var settings

    var body: some View {
        LoadingRow(title: mood.title, style: style) {
            let tmdb = settings.tmdb
            guard let id = await tmdb.keywordID(mood.query) else { return [] }
            return try await tmdb.discover(type, CatalogParams.keyword(id, tv: type == .tv)).items
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("row-\(mood.title)")
    }
}

/// "Popular on <service>" for the services of the region (at most `limit`, in the preferred order).
struct ProviderRows: View {
    let type: MediaType
    var limit = 5
    @Environment(AppSettings.self) private var settings
    @State private var providers: [ProviderInfo]?

    var body: some View {
        let region = settings.tmdb.watchRegion
        if let providers {
            ForEach(Array(providers.enumerated()), id: \.element.id) { i, p in
                DiscoverRow(title: "Popular on \(p.name)", type: type, params: CatalogParams.popularOn(p.id, region: region), style: i % 2 == 0 ? .poster : .landscape)
            }
        } else {
            // One placeholder until the region's services are known; it loads when the stack comes near it.
            SkeletonRow().task(id: type) {
                providers = StreamingProviders.pick(from: await settings.tmdb.regionProviders(type), limit: limit)
            }
        }
    }
}

/// "Top 10 in <country>", in the ranked style of Top 10 Today.
struct CountryTopTenRow: View {
    let type: MediaType
    @Environment(AppSettings.self) private var settings

    var body: some View {
        LoadingRow(title: Top10Label.title(region: settings.tmdb.watchRegion), style: .top10) { try await settings.tmdb.topTen(type) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("row-top10-country")
    }
}

/// The Movies / TV Shows rows of Browse, in the order of the TV app: the existing rows, then streaming rows, Critically Acclaimed, Fan
/// Favourites, Hidden Gems, mood rows, decades, and the genres.
struct CatalogRowsView: View {
    let type: MediaType
    @Environment(AppSettings.self) private var settings
    @State private var genres: [Genre] = []

    var body: some View {
        let tmdb = settings.tmdb
        let tv = type == .tv
        LazyVStack(alignment: .leading, spacing: 28) {
            LoadingRow(title: tv ? "Top 10 Shows Today" : "Top 10 Movies Today", style: .top10) { try await tmdb.trending(type) }
            CountryTopTenRow(type: type)
            if tv {
                LoadingRow(title: "Airing Today", style: .landscape) { try await tmdb.list(.tv, "airing_today").items }
                LoadingRow(title: "New Episodes This Week") { try await tmdb.list(.tv, "on_the_air").items }
                LoadingRow(title: "Popular", style: .landscape) { try await tmdb.list(.tv, "popular").items }
                LoadingRow(title: "Top Rated") { try await tmdb.list(.tv, "top_rated").items }
            } else {
                LoadingRow(title: "In Theaters Now", style: .landscape) { try await tmdb.list(.movie, "now_playing").items }
                LoadingRow(title: "Popular") { try await tmdb.list(.movie, "popular").items }
                LoadingRow(title: "Top Rated", style: .landscape) { try await tmdb.list(.movie, "top_rated").items }
            }

            ProviderRows(type: type, limit: 5)
            DiscoverRow(title: "Critically Acclaimed", type: type, params: CatalogParams.criticallyAcclaimed(tv: tv), style: .landscape)
            DiscoverRow(title: "Fan Favourites", type: type, params: CatalogParams.fanFavourites)
            DiscoverRow(title: "Hidden Gems", type: type, params: CatalogParams.hiddenGems, style: .landscape)
            ForEach(Array(MoodRow.all.enumerated()), id: \.element) { i, mood in
                MoodRowView(mood: mood, type: type, style: i % 2 == 0 ? .poster : .landscape)
            }
            ForEach(Array(Decade.all.enumerated()), id: \.element) { i, d in
                DiscoverRow(title: d.title, type: type, params: CatalogParams.decade(d, tv: tv), style: i % 2 == 0 ? .poster : .landscape)
            }

            if !tv { LoadingRow(title: "Coming Soon") { try await tmdb.list(.movie, "upcoming").items } }

            ForEach(Array(genres.enumerated()), id: \.element.id) { i, g in
                DiscoverRow(title: g.name, type: type, params: ["with_genres": String(g.id)], style: i % 2 == 0 ? .landscape : .poster)
            }
        }
        .task(id: type) { genres = (try? await tmdb.genres(type)) ?? [] }
    }
}

// MARK: - Because you liked

/// Up to two rows about people behind titles the profile liked, watched or finished: a director (a series' creator) or lead actor who is in
/// several of them, else the latest title's. Loaded when scrolled near; a person with fewer than 4 titles left to suggest is skipped.
struct BecauseYouLikedRows: View {
    @Environment(AppSettings.self) private var settings
    @Environment(Library.self) private var library
    @State private var rows: [LikedRow]?

    struct LikedRow: Identifiable {
        let person: Lead
        let items: [MediaItem]
        let sources: Set<MediaRef>
        var id: Int { person.id }
    }

    private struct Key: Hashable { let sources: [MediaRef]; let policy: KidsPolicy? }

    var body: some View {
        let sources = library.recommendationSeeds(limit: 8)
        if settings.kidsPolicy == nil, !sources.isEmpty {
            VStack(alignment: .leading, spacing: 28) {
                if let rows {
                    ForEach(rows) { row in
                        let shown = row.items.filter { !row.sources.contains($0.ref) && !library.isWatched($0.ref) && library.rating(for: $0.ref) >= 0 }
                        if !shown.isEmpty {
                            MediaRow(title: "Because you liked \(row.person.name)", items: shown)
                                .accessibilityElement(children: .contain)
                                .accessibilityIdentifier("liked-\(row.person.id)")
                        }
                    }
                } else {
                    SkeletonRow()
                }
            }
            // Loads when the stack comes near, and again when what was liked or watched changes.
            .task(id: Key(sources: sources.map(\.ref), policy: settings.kidsPolicy)) { await load(sources) }
        }
    }

    private func load(_ sources: [MediaItem]) async {
        guard settings.kidsPolicy == nil, !sources.isEmpty else { rows = []; return }
        let tmdb = settings.tmdb
        // Who is behind each title (cached details), most recent first.
        let leads: [[Lead]] = await withTaskGroup(of: (Int, [Lead]).self) { group in
            for (i, s) in sources.enumerated() { group.addTask { (i, (try? await tmdb.details(s.ref).leads) ?? []) } }
            var out = [[Lead]](repeating: [], count: sources.count)
            for await (i, l) in group { out[i] = l }
            return out
        }
        // The people behind the "Because you watched" titles have their rows already.
        var excluded = Set<Int>()
        for l in leads.prefix(2) {
            if let d = l.first(where: \.isDirector) { excluded.insert(d.id) }
            if let a = l.first(where: { !$0.isDirector }) { excluded.insert(a.id) }
        }
        var built: [LikedRow] = []
        for person in PersonRanking.rank(leads, excluded: excluded).prefix(6) where built.count < 2 {
            if Task.isCancelled { return }
            let from = person.titles.map { sources[$0] }
            let type = from.first?.type ?? .movie
            let known = Set(from.map(\.ref) + sources.map(\.ref))
            let items: [MediaItem]
            if type == .movie {
                items = (try? await tmdb.discover(.movie, CatalogParams.people(person.lead.id)).items) ?? []
            } else {
                items = ((try? await tmdb.personCredits(person.lead.id, .tv)) ?? []).filter { $0.posterPath != nil }
            }
            let usable = items.filter { !known.contains($0.ref) && !library.isWatched($0.ref) && library.rating(for: $0.ref) >= 0 }
            if usable.count >= 4 { built.append(LikedRow(person: person.lead, items: items, sources: known)) }
        }
        if !Task.isCancelled { rows = built }
    }
}
