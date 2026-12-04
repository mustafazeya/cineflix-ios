import Foundation

nonisolated enum MediaType: String, Codable, Hashable, Sendable {
    case movie, tv

    var label: String { self == .movie ? "Movie" : "Series" }
}

nonisolated struct MediaRef: Hashable, Codable, Sendable {
    let type: MediaType
    let id: Int

    var key: String { "\(type.rawValue):\(id)" }
}

nonisolated struct MediaItem: Hashable, Codable, Sendable {
    var id: Int
    var type: MediaType
    var title: String
    var overview: String = ""
    var posterPath: String?
    var backdropPath: String?
    var voteAverage: Double = 0
    var voteCount: Int = 0
    var date: String?
    var genreIDs: [Int] = []
    var popularity: Double = 0
    var episodeCount: Int = 0
    /// What TMDB said about the title when it was loaded. Entries saved before these were kept have neither.
    var adult: Bool?
    var originalTitle: String?

    var ref: MediaRef { MediaRef(type: type, id: id) }
    var year: String? { date.flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil } }
    var rating: String? { voteAverage > 0 ? String(format: "%.1f", voteAverage) : nil }
}
