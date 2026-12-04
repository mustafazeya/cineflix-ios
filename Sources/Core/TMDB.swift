import Foundation

struct Genre: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
}

struct SeasonInfo: Codable, Hashable, Sendable {
    let seasonNumber: Int
    let episodeCount: Int
    let name: String?
}

struct Episode: Codable, Hashable, Sendable, Identifiable {
    let episodeNumber: Int
    let name: String?
    let overview: String?
    let stillPath: String?
    let airDate: String?
    let runtime: Int?

    var id: Int { episodeNumber }
    var aired: Bool {
        guard let airDate, !airDate.isEmpty else { return true }
        return airDate <= TMDB.today
    }
}

struct CastMember: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    let character: String?
    let profilePath: String?
}

struct Person: Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    let profilePath: String?
    let department: String?
    let knownFor: String
}

struct TitleDetails: Sendable {
    var item: MediaItem
    var tagline: String?
    var runtime: Int?
    var numberOfSeasons: Int
    var seasons: [SeasonInfo]
    var genres: [Genre]
    var cast: [CastMember]
    var credit: String?
    var trailerKey: String?
    var recommendations: [MediaItem]
    var certification: String?
    var logoPath: String?
    /// The collection (franchise) a movie belongs to.
    var collection: CollectionRef?
    /// Its director (a series' creator) and top-billed actors, for "Because you liked" rows.
    var leads: [Lead] = []
}

/// A TMDB collection: its movies in release order.
struct CollectionInfo: Sendable {
    var id: Int
    var name: String
    var overview: String
    var posterPath: String?
    var backdropPath: String?
    var parts: [MediaItem]

    var yearSpan: String? { CollectionOrder.yearSpan(parts.map(\.date)) }
    var countText: String { "\(parts.count) movie\(parts.count == 1 ? "" : "s")" }
}

struct ItemPage: Sendable {
    var items: [MediaItem]
    var totalPages: Int
}

// MARK: - Raw TMDB payloads

private struct RawItem: Decodable {
    let id: Int
    let mediaType: String?
    let title: String?
    let name: String?
    let originalTitle: String?
    let originalName: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let voteAverage: Double?
    let voteCount: Int?
    let releaseDate: String?
    let firstAirDate: String?
    let genreIds: [Int]?
    let popularity: Double?
    let episodeCount: Int?
    let adult: Bool?

    /// Flagged adult by TMDB, or a little-known title that is named like an erotic one.
    var isAdult: Bool {
        adult == true || AdultContent.titleLooksErotic([title, name, originalTitle, originalName], voteCount: voteCount)
    }

    func item(default type: MediaType?) -> MediaItem? {
        guard let t = mediaType.flatMap(MediaType.init(rawValue:)) ?? type else { return nil }
        let date = (releaseDate?.isEmpty == false) ? releaseDate : firstAirDate
        return MediaItem(id: id, type: t, title: title ?? name ?? "", overview: overview ?? "",
                         posterPath: posterPath, backdropPath: backdropPath,
                         voteAverage: voteAverage ?? 0, voteCount: voteCount ?? 0,
                         date: date, genreIDs: genreIds ?? [], popularity: popularity ?? 0,
                         episodeCount: episodeCount ?? 0, adult: adult, originalTitle: originalTitle ?? originalName)
    }
}

private struct RawPage: Decodable {
    let results: [RawItem]
    let totalPages: Int?
}

private struct RawDetails: Decodable {
    struct Credits: Decodable {
        struct Crew: Decodable { let id: Int?; let job: String?; let name: String }
        let cast: [CastMember]?
        let crew: [Crew]?
    }
    struct Videos: Decodable {
        struct Video: Decodable { let key: String; let site: String; let type: String; let official: Bool? }
        let results: [Video]
    }
    struct Recs: Decodable { let results: [RawItem] }
    struct ReleaseDates: Decodable {
        struct Country: Decodable {
            struct Release: Decodable { let certification: String? }
            let iso31661: String
            let releaseDates: [Release]
        }
        let results: [Country]
    }
    struct ContentRatings: Decodable {
        struct Rating: Decodable { let iso31661: String; let rating: String? }
        let results: [Rating]
    }
    struct Images: Decodable {
        struct Logo: Decodable { let filePath: String; let iso6391: String?; let voteAverage: Double? }
        let logos: [Logo]?
    }
    struct Creator: Decodable { let id: Int?; let name: String }

    let keywords: KeywordListPayload?
    let id: Int
    let adult: Bool?
    let title: String?
    let name: String?
    let originalTitle: String?
    let originalName: String?
    let overview: String?
    let tagline: String?
    let posterPath: String?
    let backdropPath: String?
    let voteAverage: Double?
    let voteCount: Int?
    let releaseDate: String?
    let firstAirDate: String?
    let runtime: Int?
    let episodeRunTime: [Int]?
    let numberOfSeasons: Int?
    let genres: [Genre]?
    let seasons: [SeasonInfo]?
    let credits: Credits?
    let createdBy: [Creator]?
    let videos: Videos?
    let recommendations: Recs?
    let releaseDates: ReleaseDates?
    let contentRatings: ContentRatings?
    let images: Images?
    let belongsToCollection: CollectionRef?
}

private struct RawVideoList: Decodable {
    struct Item: Decodable { let key: String; let site: String?; let type: String?; let official: Bool? }
    let results: [Item]
}

private struct CollectionSearch: Decodable { let results: [CollectionRef] }
private struct RawSeason: Decodable { let episodes: [Episode] }
private struct RawGenres: Decodable { let genres: [Genre] }
private struct RawCredits: Decodable { let cast: [RawItem] }
private struct RawPeople: Decodable {
    struct P: Decodable {
        let id: Int
        let name: String
        let profilePath: String?
        let knownForDepartment: String?
        let knownFor: [RawItem]?
        let adult: Bool?
    }
    let results: [P]
}
private struct RawImages: Decodable {
    let logos: [RawDetails.Images.Logo]?
}

// MARK: - Response cache

actor ResponseCache {
    static let shared = ResponseCache()
    private var store: [URL: (Date, Data)] = [:]

    func get(_ url: URL, ttl: TimeInterval) -> Data? {
        guard let (at, data) = store[url], Date().timeIntervalSince(at) < ttl else { return nil }
        return data
    }

    func set(_ url: URL, _ data: Data) {
        if store.count > 400 { store.removeAll() }
        store[url] = (Date(), data)
    }

    func clear() { store.removeAll() }
}

/// "Because you watched" lists, kept for the session so the Home screen does not ask again.
final class RecommendationCache {
    static let shared = RecommendationCache()
    private var store: [String: [MediaItem]] = [:]
    func get(_ key: String) -> [MediaItem]? { store[key] }
    func set(_ key: String, _ items: [MediaItem]) { store[key] = items }
}

// MARK: - Client

struct TMDB: Sendable {
    let token: String
    let language: String
    let region: String
    /// Set while a kids profile is active. Everything this client returns is then limited by the policy.
    var kids: KidsPolicy?

    /// UI tests point this at a local stand-in with -cf.tmdbBase.
    nonisolated(unsafe) static var endpoint = UserDefaults.standard.string(forKey: "cf.tmdbBase") ?? "https://api.themoviedb.org/3"

    static var today: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }

    static func image(_ path: String?, _ size: String = "w342") -> URL? {
        guard let path, !path.isEmpty else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/\(size)\(path)")
    }

    enum Failure: LocalizedError {
        case noToken
        case http(Int)
        case blocked

        var errorDescription: String? {
            switch self {
            case .blocked: "Not available on this profile"
            case .noToken: "Add your TMDB token in Settings."
            case .http(let code): "TMDB request failed (\(code))."
            }
        }
    }

    private func fetch<T: Decodable>(_ path: String, _ query: [String: String] = [:], ttl: TimeInterval = 1800) async throws -> T {
        guard !token.isEmpty else { throw Failure.noToken }
        var q = AdultContent.requestQuery(query, language: language)
        var headers = ["Accept": "application/json"]
        if token.count > 40 { headers["Authorization"] = "Bearer \(token)" } else { q["api_key"] = token }

        var comps = URLComponents(string: Self.endpoint + path)!
        comps.queryItems = q.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let url = comps.url!

        let data: Data
        if let cached = await ResponseCache.shared.get(url, ttl: ttl) {
            data = cached
        } else {
            var req = URLRequest(url: url, timeoutInterval: 15)
            headers.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
            let (d, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { throw Failure.http(code) }
            await ResponseCache.shared.set(url, d)
            data = d
        }
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(T.self, from: data)
    }

    private func playable(_ raw: [RawItem], _ type: MediaType?) -> [MediaItem] {
        raw.filter { !$0.isAdult }.compactMap { $0.item(default: type) }.filter { $0.posterPath != nil || $0.backdropPath != nil }
    }

    /// For a kids profile, drops everything that is not kid-safe. Other profiles get the list unchanged.
    private func limited(_ items: [MediaItem]) async -> [MediaItem] {
        guard let kids else { return items }
        return await KidsFilter.shared.filter(items, policy: kids, tmdb: self)
    }

    /// Drops the titles with an erotic keyword (one check per title, remembered for the session). Used for search, recommendations and
    /// collection parts only; the big rows are limited through the discover query, and person credits by the adult flag and title rule.
    private func screened(_ items: [MediaItem]) async -> [MediaItem] {
        await AdultScreen.shared.filter(items, tmdb: self)
    }

    /// The names of a title's keywords, nil when the request fails.
    func keywordNames(_ ref: MediaRef) async -> [String]? {
        guard let p: KeywordListPayload = try? await fetch("/\(ref.type.rawValue)/\(ref.id)/keywords", ttl: 86400) else { return nil }
        return p.names
    }

    /// The id of an erotic keyword by its exact name (kept 30 days), nil when TMDB has none by that name.
    func eroticKeywordID(_ name: String) async -> Int? {
        await KeywordCache().resolve(name, exactOnly: true) { q in
            guard let p: KeywordSearchPayload = try? await fetch("/search/keyword", ["query": q], ttl: 86400) else { return [] }
            return p.results.map { ($0.id, $0.name) }
        }
    }

    // MARK: Ratings

    /// A title's US maturity rating: movies from /movie/ID/release_dates, series from /tv/ID/content_ratings.
    func usRating(_ ref: MediaRef) async -> RatingLookup {
        do {
            if ref.type == .movie {
                let r: RawDetails.ReleaseDates = try await fetch("/movie/\(ref.id)/release_dates", ttl: 86400)
                return .found(Self.movieRating(r))
            }
            let r: RawDetails.ContentRatings = try await fetch("/tv/\(ref.id)/content_ratings", ttl: 86400)
            return .found(Self.tvRating(r))
        } catch {
            return .failed
        }
    }

    fileprivate static func movieRating(_ r: RawDetails.ReleaseDates?) -> MaturityRating? {
        let us = (r?.results ?? []).filter { $0.iso31661 == "US" }.flatMap(\.releaseDates)
        return MaturityRating.strictest(us.map { MaturityRating(movieCertification: $0.certification) })
    }

    fileprivate static func tvRating(_ r: RawDetails.ContentRatings?) -> MaturityRating? {
        MaturityRating.strictest((r?.results ?? []).filter { $0.iso31661 == "US" }.map { MaturityRating(tvRating: $0.rating) })
    }

    // MARK: Lists

    func trending(_ type: MediaType?, week: Bool = false) async throws -> [MediaItem] {
        let p: RawPage = try await fetch("/trending/\(type?.rawValue ?? "all")/\(week ? "week" : "day")")
        return await limited(playable(p.results, type))
    }

    /// kind: popular, top_rated, now_playing, upcoming, on_the_air, airing_today
    func list(_ type: MediaType, _ kind: String, page: Int = 1) async throws -> ItemPage {
        let p: RawPage = try await fetch("/\(type.rawValue)/\(kind)", ["page": String(page), "region": region])
        return ItemPage(items: await limited(playable(p.results, type)), totalPages: p.totalPages ?? 1)
    }

    func discover(_ type: MediaType, _ params: [String: String]) async throws -> ItemPage {
        var q = ["sort_by": "popularity.desc", "vote_count.gte": "50"]
        params.forEach { q[$0.key] = $0.value }
        if let kids { q = kids.discover(type, q) }
        q = AdultContent.discoverQuery(q, keywordIDs: await AdultScreen.shared.idsForDiscover(self))
        let p: RawPage = try await fetch("/discover/\(type.rawValue)", q)
        return ItemPage(items: await limited(playable(p.results, type)), totalPages: p.totalPages ?? 1)
    }

    private func find(_ query: String) async throws -> [MediaItem] {
        let p: RawPage = try await fetch("/search/multi", ["query": query, "include_adult": "false"], ttl: 300)
        return await limited(playable(p.results, nil))
    }

    /// A list page without the kids filter, for the local title list (the filter is applied to whatever a search picks from it).
    func rawList(_ type: MediaType, _ kind: String, page: Int) async -> [MediaItem] {
        guard let p: RawPage = try? await fetch("/\(type.rawValue)/\(kind)", ["page": String(page)]) else { return [] }
        return playable(p.results, type)
    }

    func search(_ query: String) async throws -> [MediaItem] {
        let first = try await find(query)
        let close = first.filter { SmartSearch.similarity(query, $0.title) >= 0.8 }.count
        // Plenty of close matches: TMDB understood the text, nothing to correct.
        if first.count >= 5 && close >= 3 { return await finalCheck(first) }

        // Otherwise also try likely corrections of what was typed, and the popular titles kept on this phone (they catch slips
        // no correction guesses, such as a missing letter), and rank everything by how close the title is.
        let corrected = await withTaskGroup(of: [MediaItem].self) { group in
            for v in SmartSearch.variants(query) { group.addTask { (try? await find(v)) ?? [] } }
            var lists: [[MediaItem]] = []
            for await list in group { lists.append(list) }
            return lists
        }
        let pool = AdultContent.visible(await TitlePool.shared.items(self)).filter { SmartSearch.similarity(query, $0.title) >= 0.7 }
        let fromPool = await limited(pool)

        let ranked = SearchMerge.ranked(query: query, lists: [first] + corrected + [fromPool])
        return await finalCheck(ranked.isEmpty ? first : ranked)
    }

    /// The last step of a search, after merging and ranking and before the list is cut: the same check as the title page, on a few more
    /// titles than will be shown, so what survives is not blocked by the page it opens.
    private func finalCheck(_ ranked: [MediaItem]) async -> [MediaItem] {
        let checked = await screened(Array(ranked.prefix(SearchMerge.checkCount)))
        return Array(checked.prefix(SearchMerge.limit))
    }

    func genres(_ type: MediaType) async throws -> [Genre] {
        let g: RawGenres = try await fetch("/genre/\(type.rawValue)/list", ttl: 86400)
        return g.genres
    }

    // MARK: People

    /// The people of a result. The titles they are known for go through the same check as search results.
    private func people(_ raw: RawPeople) async -> [Person] {
        let list = raw.results.filter { $0.adult != true }
        let titles = list.map { ($0.knownFor ?? []).filter { !$0.isAdult }.compactMap { $0.item(default: nil) }.prefix(3) }
        let allowed = Set(await screened(titles.flatMap { Array($0) }).map(\.ref))
        return zip(list, titles).map { p, items in
            let known = items.filter { allowed.contains($0.ref) }.prefix(2).map(\.title).joined(separator: ", ")
            return Person(id: p.id, name: p.name, profilePath: p.profilePath, department: p.knownForDepartment, knownFor: known)
        }
    }

    func searchPeople(_ query: String) async throws -> [Person] {
        let r: RawPeople = try await fetch("/search/person", ["query": query, "include_adult": "false"], ttl: 300)
        return await people(r)
    }

    func popularPeople() async throws -> [Person] {
        let r: RawPeople = try await fetch("/person/popular")
        return await people(r).filter { $0.department == "Acting" }
    }

    func personCredits(_ id: Int, _ type: MediaType) async throws -> [MediaItem] {
        let r: RawCredits = try await fetch("/person/\(id)/\(type == .tv ? "tv_credits" : "movie_credits")")
        return await limited(playable(r.cast, type))
    }

    // MARK: Titles

    func season(_ id: Int, _ number: Int) async throws -> [Episode] {
        let s: RawSeason = try await fetch("/tv/\(id)/season/\(number)")
        return s.episodes
    }

    /// The YouTube key of a title's trailer (or teaser), for the preview clips. Kept for a day.
    func trailerKey(_ ref: MediaRef) async -> String? {
        let lang = String(language.prefix(2))
        guard let v: RawVideoList = try? await fetch("/\(ref.type.rawValue)/\(ref.id)/videos", ["include_video_language": "\(lang),en,null"], ttl: 86400) else { return nil }
        let youtube = v.results.filter { $0.site == "YouTube" }
        return (youtube.first { $0.type == "Trailer" && $0.official == true } ?? youtube.first { $0.type == "Trailer" } ?? youtube.first { $0.type == "Teaser" })?.key
    }

    func logo(_ ref: MediaRef) async -> String? {
        let lang = String(language.prefix(2))
        guard let r: RawImages = try? await fetch("/\(ref.type.rawValue)/\(ref.id)/images",
                                                  ["language": "", "include_image_language": "\(lang),en,null"], ttl: 86400)
        else { return nil }
        return Self.bestLogo(r.logos ?? [], lang: lang)
    }

    fileprivate static func bestLogo(_ logos: [RawDetails.Images.Logo], lang: String) -> String? {
        func rank(_ l: RawDetails.Images.Logo) -> Int { l.iso6391 == lang ? 2 : (l.iso6391 == "en" ? 1 : 0) }
        return logos.filter { $0.filePath.hasSuffix(".png") }
            .sorted { rank($0) != rank($1) ? rank($0) > rank($1) : ($0.voteAverage ?? 0) > ($1.voteAverage ?? 0) }
            .first?.filePath
    }

    func details(_ ref: MediaRef) async throws -> TitleDetails {
        let lang = String(language.prefix(2))
        let extra = ref.type == .movie
            ? "credits,videos,recommendations,release_dates,images,keywords"
            : "credits,videos,recommendations,content_ratings,images,keywords"
        let d: RawDetails = try await fetch("/\(ref.type.rawValue)/\(ref.id)",
                                            ["append_to_response": extra, "include_image_language": "\(lang),en,null"])
        let blockedTitle = AdultContent.blocks(adult: d.adult, titles: [d.title, d.name, d.originalTitle, d.originalName],
                                               voteCount: d.voteCount, keywordNames: d.keywords?.names ?? [])
        AdultScreen.shared.record(ref, blocked: blockedTitle)
        if blockedTitle { throw Failure.blocked }
        if let kids {
            let rating = ref.type == .movie ? Self.movieRating(d.releaseDates) : Self.tvRating(d.contentRatings)
            KidsFilter.shared.record(ref, rating: rating)
            guard d.adult != true, kids.genresAllowed((d.genres ?? []).map(\.id)), kids.allows(rating) else { throw Failure.blocked }
        }
        let date = (d.releaseDate?.isEmpty == false) ? d.releaseDate : d.firstAirDate
        let item = MediaItem(id: d.id, type: ref.type, title: d.title ?? d.name ?? "", overview: d.overview ?? "",
                             posterPath: d.posterPath, backdropPath: d.backdropPath,
                             voteAverage: d.voteAverage ?? 0, voteCount: d.voteCount ?? 0, date: date,
                             genreIDs: (d.genres ?? []).map(\.id), adult: d.adult, originalTitle: d.originalTitle ?? d.originalName)

        let videos = (d.videos?.results ?? []).filter { $0.site == "YouTube" }
        let trailer = videos.first { $0.type == "Trailer" && $0.official == true }
            ?? videos.first { $0.type == "Trailer" } ?? videos.first

        let country = region.isEmpty ? "US" : region
        var cert: String?
        if ref.type == .movie {
            let list = d.releaseDates?.results ?? []
            let match = list.first { $0.iso31661 == country } ?? list.first { $0.iso31661 == "US" }
            cert = match?.releaseDates.compactMap(\.certification).first { !$0.isEmpty }
        } else {
            let list = d.contentRatings?.results ?? []
            cert = (list.first { $0.iso31661 == country } ?? list.first { $0.iso31661 == "US" })?.rating
        }

        var credit: String?
        if let creators = d.createdBy, !creators.isEmpty {
            credit = "Created by " + creators.map(\.name).joined(separator: ", ")
        } else {
            let directors = (d.credits?.crew ?? []).filter { $0.job == "Director" }.map(\.name)
            if !directors.isEmpty { credit = "Directed by " + directors.joined(separator: ", ") }
        }

        var leads: [Lead] = []
        if let creator = d.createdBy?.first, let id = creator.id { leads.append(Lead(id: id, name: creator.name, isDirector: true)) }
        else if let director = (d.credits?.crew ?? []).first(where: { $0.job == "Director" }), let id = director.id { leads.append(Lead(id: id, name: director.name, isDirector: true)) }
        leads += (d.credits?.cast ?? []).prefix(3).map { Lead(id: $0.id, name: $0.name) }

        return TitleDetails(
            item: item,
            tagline: (d.tagline?.isEmpty == false) ? d.tagline : nil,
            runtime: d.runtime ?? d.episodeRunTime?.first,
            numberOfSeasons: d.numberOfSeasons ?? 0,
            seasons: (d.seasons ?? []).filter { $0.seasonNumber > 0 && $0.episodeCount > 0 },
            genres: d.genres ?? [],
            cast: Array((d.credits?.cast ?? []).prefix(20)),
            credit: credit,
            trailerKey: trailer?.key,
            recommendations: await screened(await limited(playable(d.recommendations?.results ?? [], ref.type).filter { $0.posterPath != nil })),
            certification: (cert?.isEmpty == false) ? cert : nil,
            logoPath: Self.bestLogo(d.images?.logos ?? [], lang: lang),
            collection: ref.type == .movie ? d.belongsToCollection : nil,
            leads: leads
        )
    }

    /// Titles like this one: TMDB's recommendations, or its similar titles when there are none.
    func recommendations(_ ref: MediaRef) async -> [MediaItem] {
        let key = "\(ref.key)|\(kids?.maxRating.code ?? "-")"
        if let cached = RecommendationCache.shared.get(key) { return cached }
        var items: [MediaItem] = []
        for kind in ["recommendations", "similar"] {
            guard let p: RawPage = try? await fetch("/\(ref.type.rawValue)/\(ref.id)/\(kind)") else { continue }
            items = await screened(await limited(playable(p.results, ref.type).filter { $0.posterPath != nil }))
            if !items.isEmpty { break }
        }
        if !Task.isCancelled { RecommendationCache.shared.set(key, items) }     // a row scrolled away mid-load must not cache an empty list
        return items
    }

    /// A collection with its movies in release order (parts without a date last). Like recommendations, parts without artwork are
    /// dropped and a kids profile only gets what its policy allows. Throws `blocked` when a kids profile is left with nothing.
    func collection(_ id: Int) async throws -> CollectionInfo {
        let c: CollectionPayload = try await fetch("/collection/\(id)")
        let items = (c.parts ?? []).filter { $0.adult != true && !AdultContent.titleLooksErotic([$0.title, $0.originalTitle], voteCount: $0.voteCount) }.map { p in
            MediaItem(id: p.id, type: .movie, title: p.title ?? "", overview: p.overview ?? "", posterPath: p.posterPath,
                      backdropPath: p.backdropPath, voteAverage: p.voteAverage ?? 0, voteCount: p.voteCount ?? 0,
                      date: (p.releaseDate?.isEmpty == false) ? p.releaseDate : nil, genreIDs: p.genreIds ?? [], popularity: p.popularity ?? 0)
        }.filter { $0.posterPath != nil || $0.backdropPath != nil }
        let parts = CollectionOrder.sorted(await screened(await limited(items)), date: \.date)
        if parts.isEmpty, kids != nil || !(c.parts ?? []).isEmpty { throw Failure.blocked }
        return CollectionInfo(id: c.id, name: c.name, overview: c.overview ?? "", posterPath: c.posterPath, backdropPath: c.backdropPath, parts: parts)
    }

    /// Collections whose name matches the text (one request). A kids profile gets none: a collection has no rating of its own.
    func searchCollections(_ query: String) async -> [CollectionRef] {
        guard kids == nil, let p: CollectionSearch = try? await fetch("/search/collection", ["query": query, "include_adult": "false"], ttl: 300) else { return [] }
        // Like a title, a collection is dropped when its name is erotic or when its movies are all blocked (the screen would open empty).
        let shown = p.results.filter { ($0.posterPath != nil || $0.backdropPath != nil) && !AdultContent.titleLooksErotic([$0.name], voteCount: nil) }
        let open = await withTaskGroup(of: Int?.self) { group in
            for c in shown.prefix(6) { group.addTask { (try? await self.collection(c.id)) == nil ? nil : c.id } }
            var ids = Set<Int>()
            for await id in group { if let id { ids.insert(id) } }
            return ids
        }
        return shown.prefix(6).filter { open.contains($0.id) }
    }

    /// The region the availability and "Top 10 in" rows use: the Region setting, US when it is empty.
    var watchRegion: String { region.trimmingCharacters(in: .whitespaces).isEmpty ? "US" : region.trimmingCharacters(in: .whitespaces).uppercased() }

    /// The streaming services of the region, by display priority.
    func regionProviders(_ type: MediaType) async -> [ProviderInfo] {
        guard let p: ProviderListPayload = try? await fetch("/watch/providers/\(type.rawValue)", ["watch_region": watchRegion], ttl: 86400) else { return [] }
        return StreamingProviders.sortedForFilter(p.providers)
    }

    /// The tiles of the Streaming page and of service search: the preferred services first, then the rest of the region's list.
    func streamingServices() async -> [ProviderInfo] {
        StreamingProviders.tiles(from: await regionProviders(.movie))
    }

    /// The id of a TMDB keyword by name (kept 30 days), nil when there is none.
    func keywordID(_ query: String) async -> Int? {
        await KeywordCache().resolve(query) { q in
            guard let p: KeywordSearchPayload = try? await fetch("/search/keyword", ["query": q], ttl: 86400) else { return [] }
            return p.results.map { ($0.id, $0.name) }
        }
    }

    /// "Top 10 in <country>": movies from the region's popular list, series from what is popular on its subscription services.
    func topTen(_ type: MediaType) async throws -> [MediaItem] {
        if type == .movie { return Array(try await list(.movie, "popular").items.prefix(10)) }
        return Array(try await discover(.tv, CatalogParams.topTenTV(region: watchRegion)).items.prefix(10))
    }

    /// The episode after (season, episode), crossing into the next season. Only aired episodes.
    func nextEpisode(showID: Int, season: Int, episode: Int) async -> (season: Int, episode: Episode)? {
        guard let eps = try? await self.season(showID, season) else { return nil }
        let aired = eps.filter(\.aired)
        if let i = aired.firstIndex(where: { $0.episodeNumber == episode }), i + 1 < aired.count {
            return (season, aired[i + 1])
        }
        guard let d = try? await details(MediaRef(type: .tv, id: showID)),
              let next = d.seasons.first(where: { $0.seasonNumber > season }),
              let first = (try? await self.season(showID, next.seasonNumber))?.first(where: \.aired)
        else { return nil }
        return (next.seasonNumber, first)
    }
}
