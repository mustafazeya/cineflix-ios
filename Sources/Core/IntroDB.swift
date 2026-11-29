import Foundation

/// A button the player offers: "Skip Intro" or "Skip Recap", and where it jumps to.
struct SkipOffer: Equatable, Sendable {
    let label: String
    let to: Double
}

/// When the opening credits and the recap of an episode run, in seconds. Empty when nothing is known.
struct IntroSegments: Equatable, Sendable {
    var intro: [Range<Double>] = []
    var recap: [Range<Double>] = []

    /// The segment the position is inside (a second early, and not in the last two seconds, where skipping makes no sense).
    func offer(at position: Double) -> SkipOffer? {
        for (kind, list) in [("Skip Recap", recap), ("Skip Intro", intro)] {
            if let s = list.first(where: { position >= $0.lowerBound - 1 && position < $0.upperBound - 2 }) { return SkipOffer(label: kind, to: s.upperBound) }
        }
        return nil
    }
}

/// TheIntroDB: public timestamps for TMDB titles. Only the title's TMDB number and the season and episode are sent.
enum IntroDB {
    private struct Segment: Decodable { let startMs: Double?; let endMs: Double? }
    private struct Answer: Decodable { let intro: [Segment]?; let recap: [Segment]? }

    private actor Cache {
        var values: [String: IntroSegments] = [:]
        func get(_ key: String) -> IntroSegments? { values[key] }
        func set(_ key: String, _ value: IntroSegments) { values[key] = value }
    }
    private static let cache = Cache()

    /// A missing start means the segment begins at the very start. Empty or tiny segments are noise.
    private static func ranges(_ list: [Segment]?) -> [Range<Double>] {
        (list ?? []).compactMap { s in
            guard let end = s.endMs.map({ $0 / 1000 }) else { return nil }
            let start = (s.startMs ?? 0) / 1000
            return end - start >= 3 ? start..<end : nil
        }
    }

    static func segments(_ type: MediaType, id: Int, season: Int?, episode: Int?) async -> IntroSegments {
        if type == .tv, season == nil || episode == nil { return IntroSegments() }
        let key = "\(type.rawValue):\(id):\(season ?? 0):\(episode ?? 0)"
        if let hit = await cache.get(key) { return hit }
        // UI tests point this at a local stand-in with -cf.introBase.
        var comps = URLComponents(string: UserDefaults.standard.string(forKey: "cf.introBase") ?? "https://api.theintrodb.org/v4/media")!
        comps.queryItems = [URLQueryItem(name: "tmdb_id", value: String(id)), URLQueryItem(name: "type", value: type == .movie ? "movie" : "tv")]
        if type == .tv { comps.queryItems? += [URLQueryItem(name: "season", value: String(season ?? 1)), URLQueryItem(name: "episode", value: String(episode ?? 1))] }
        guard let url = comps.url else { return IntroSegments() }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return IntroSegments() }
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            let none = IntroSegments()
            await cache.set(key, none)
            return none
        }
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        let found = (try? dec.decode(Answer.self, from: data)).map { IntroSegments(intro: ranges($0.intro), recap: ranges($0.recap)) } ?? IntroSegments()
        await cache.set(key, found)
        return found
    }
}
