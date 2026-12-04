import Foundation

/// The collection a movie belongs to, as TMDB names it in the movie's details and in collection search results.
nonisolated struct CollectionRef: Hashable, Codable, Sendable {
    let id: Int
    let name: String
    var posterPath: String?
    var backdropPath: String?
}

/// `GET /collection/{id}` (and the `belongs_to_collection` of a movie, which has the same first four fields). The keys are snake case.
nonisolated struct CollectionPayload: Decodable, Sendable {
    struct Part: Decodable, Sendable {
        let id: Int
        let title: String?
        let overview: String?
        let posterPath: String?
        let backdropPath: String?
        let releaseDate: String?
        let voteAverage: Double?
        let voteCount: Int?
        let genreIds: [Int]?
        let popularity: Double?
        let adult: Bool?
        let originalTitle: String?
    }

    let id: Int
    let name: String
    var overview: String?
    var posterPath: String?
    var backdropPath: String?
    var parts: [Part]?
}

/// Ordering and picking rules for a collection, kept apart from the views (and the TV app uses the same rules).
nonisolated enum CollectionOrder {
    /// Release date ascending. Parts without a date go last. Equal dates keep TMDB's order.
    static func sorted<T>(_ items: [T], date: (T) -> String?) -> [T] {
        items.enumerated().sorted { a, b in
            let da = date(a.element) ?? "", db = date(b.element) ?? ""
            if da.isEmpty != db.isEmpty { return !da.isEmpty }
            if da != db { return da < db }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// "2016-2023", or just "2016" when it is one year, nil when no part has a date.
    static func yearSpan(_ dates: [String?]) -> String? {
        let years = dates.compactMap { $0 }.filter { $0.count >= 4 }.map { String($0.prefix(4)) }.sorted()
        guard let first = years.first, let last = years.last else { return nil }
        return first == last ? first : "\(first)-\(last)"
    }

    /// The part to play: the first one not watched yet, or the first when all are watched. Parts not released yet (`today` is a
    /// yyyy-MM-dd date) cannot be played, so they are only picked when nothing else is.
    static func next<T>(_ items: [T], today: String, date: (T) -> String?, watched: (T) -> Bool) -> T? {
        let released = items.filter { (date($0) ?? "").isEmpty || date($0)! <= today }
        let pool = released.isEmpty ? items : released
        return pool.first { !watched($0) } ?? pool.first
    }
}
