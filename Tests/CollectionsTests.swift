import XCTest

/// Parsing and ordering of TMDB collections (the TV app uses the same rules).
final class CollectionsTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String) throws -> T {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(json.utf8))
    }

    func testParsesACollectionPayload() throws {
        let c: CollectionPayload = try decode("""
        {"id":531241,"name":"Spider-Man (MCU) Collection","overview":"Peter Parker.","poster_path":"/p.jpg","backdrop_path":"/b.jpg",
         "parts":[{"id":315635,"title":"Spider-Man: Homecoming","release_date":"2017-07-05","poster_path":"/h.jpg","backdrop_path":null,
                   "overview":"x","vote_average":7.3,"vote_count":19000,"genre_ids":[28,12],"popularity":50.5,"adult":false,"media_type":"movie"},
                  {"id":634649,"title":"Spider-Man: No Way Home","release_date":"","poster_path":"/n.jpg"}]}
        """)
        XCTAssertEqual(c.id, 531241)
        XCTAssertEqual(c.posterPath, "/p.jpg")
        XCTAssertEqual(c.parts?.count, 2)
        XCTAssertEqual(c.parts?[0].releaseDate, "2017-07-05")
        XCTAssertEqual(c.parts?[0].genreIds, [28, 12])
        XCTAssertNil(c.parts?[0].backdropPath)
        XCTAssertNil(c.parts?[1].voteAverage)
    }

    func testParsesWhatAMovieSaysAboutItsCollection() throws {
        struct Movie: Decodable { let id: Int; let belongsToCollection: CollectionRef? }
        let with: Movie = try decode(#"{"id":1,"belongs_to_collection":{"id":531241,"name":"Spider-Man (MCU) Collection","poster_path":"/p.jpg","backdrop_path":null}}"#)
        XCTAssertEqual(with.belongsToCollection, CollectionRef(id: 531241, name: "Spider-Man (MCU) Collection", posterPath: "/p.jpg", backdropPath: nil))
        let without: Movie = try decode(#"{"id":2,"belongs_to_collection":null}"#)
        XCTAssertNil(without.belongsToCollection)
    }

    func testOrdersByReleaseDateWithUndatedLast() {
        let parts: [(String, String?)] = [("c", "2021-12-15"), ("undated", nil), ("a", "2017-07-05"), ("empty", ""), ("b", "2019-07-02"), ("a2", "2017-07-05")]
        let sorted = CollectionOrder.sorted(parts, date: \.1).map(\.0)
        XCTAssertEqual(sorted, ["a", "a2", "b", "c", "undated", "empty"])
    }

    func testYearSpan() {
        XCTAssertEqual(CollectionOrder.yearSpan(["2019-07-02", nil, "2017-07-05", "2021-12-15"]), "2017-2021")
        XCTAssertEqual(CollectionOrder.yearSpan(["2017-07-05", "2017-12-01"]), "2017")
        XCTAssertNil(CollectionOrder.yearSpan([nil, ""]))
    }

    func testNextToPlayIsTheFirstNotWatched() {
        let parts: [(String, String?)] = [("a", "2017-07-05"), ("b", "2019-07-02"), ("c", "2021-12-15"), ("future", "2099-01-01")]
        func next(_ watched: Set<String>) -> String? {
            CollectionOrder.next(parts, today: "2026-12-03", date: \.1, watched: { watched.contains($0.0) })?.0
        }
        XCTAssertEqual(next([]), "a")
        XCTAssertEqual(next(["a", "b"]), "c")
        // All watched: the first. A part not released yet is never the one to play while others exist.
        XCTAssertEqual(next(["a", "b", "c", "future"]), "a")
        XCTAssertEqual(next(["a", "b", "c"]), "a")
        XCTAssertEqual(CollectionOrder.next([("future", "2099-01-01" as String?)], today: "2026-12-03", date: \.1, watched: { _ in false })?.0, "future")
    }
}
