import XCTest

/// The rules that keep adult and softcore titles out (the TV app uses the same ones).
final class AdultContentTests: XCTestCase {
    func testKeywordNamesMatchIgnoringCaseAndWholeNameOnly() {
        XCTAssertTrue(AdultContent.isErotic(["Heist", "Erotic Thriller"]))
        XCTAssertTrue(AdultContent.isErotic([" SOFTCORE "]))
        XCTAssertTrue(AdultContent.isErotic(["gay softcore"]))
        XCTAssertFalse(AdultContent.isErotic(["erotic art", "softcore parody", "heist"]), "equality, not a substring")
        XCTAssertFalse(AdultContent.isErotic([]))
    }

    func testAdultFlagOrKeywordBlocksATitle() {
        XCTAssertTrue(AdultContent.blocks(adult: true, titles: [], voteCount: 5000, keywordNames: []))
        XCTAssertTrue(AdultContent.blocks(adult: false, titles: ["Heat"], voteCount: 5000, keywordNames: ["erotica"]))
        XCTAssertTrue(AdultContent.blocks(adult: nil, titles: ["Hentai Days"], voteCount: 3, keywordNames: []))
        XCTAssertFalse(AdultContent.blocks(adult: nil, titles: ["Heat"], voteCount: 5000, keywordNames: ["heist"]))
    }

    func testTitleRuleNeedsAWholeWordAndFewVotes() {
        XCTAssertTrue(AdultContent.titleLooksErotic(["Erotic Nights", nil], voteCount: 12))
        XCTAssertTrue(AdultContent.titleLooksErotic(["Fine Title", "Hentai Tales"], voteCount: 999), "original title counts")
        XCTAssertTrue(AdultContent.titleLooksErotic(["XXX"], voteCount: nil))
        XCTAssertFalse(AdultContent.titleLooksErotic(["Erotic Nights"], voteCount: 1000), "well known")
        XCTAssertFalse(AdultContent.titleLooksErotic(["Pornography of Fear", "Eroticism"], voteCount: 5), "not a whole word")
        XCTAssertFalse(AdultContent.titleLooksErotic(["Heat"], voteCount: 5))
    }

    func testTitleRuleCoversTheWidenedWordList() {
        for title in ["I Got MILFed", "Milfs Gone Wild", "Pornstar Diaries", "Gangbang Night", "BDSM Tales", "Blowjob", "Creampie Summer", "Nympho Nurse"] {
            XCTAssertTrue(AdultContent.titleLooksErotic([title], voteCount: 3), title)
        }
        XCTAssertFalse(AdultContent.titleLooksErotic(["Milford", "Gang of Four", "Creampuff"], voteCount: 3))
        XCTAssertFalse(AdultContent.titleLooksErotic(["I Got MILFed"], voteCount: 1000))
    }

    func testSavedListsHideAdultTitlesWithoutChangingThem() throws {
        let kept = MediaItem(id: 1, type: .movie, title: "Heat")
        let flagged = MediaItem(id: 2, type: .movie, title: "Fine Name", adult: true)
        let named = MediaItem(id: 3, type: .movie, title: "I Got MILFed")                      // saved before flags were kept
        let original = MediaItem(id: 4, type: .movie, title: "Fine", originalTitle: "Hentai Days")
        let popular = MediaItem(id: 5, type: .tv, title: "Erotic Tales", voteCount: 4000)
        let saved = [kept, flagged, named, original, popular]
        XCTAssertEqual(AdultContent.visible(saved).map(\.id), [1, 5])
        XCTAssertEqual(saved.count, 5, "hiding is a view of the list, nothing is removed")

        // An entry written by an older version has neither flag.
        let old = try JSONDecoder().decode(MediaItem.self, from: Data(#"{"id":9,"type":"movie","title":"Old","overview":"","voteAverage":0,"voteCount":0,"genreIDs":[],"popularity":0,"episodeCount":0}"#.utf8))
        XCTAssertNil(old.adult)
        XCTAssertFalse(AdultContent.hides(old))
    }

    private func item(_ id: Int, _ title: String, votes: Int = 5000) -> MediaItem { MediaItem(id: id, type: .movie, title: title, voteCount: votes) }

    @MainActor
    func testMergedSearchResultDropsATitleWithAnEroticKeyword() async {
        // The same title comes from the typed text, a correction and the local list; "Midnight Lessons" has an erotic keyword and a clean name.
        let clean = item(1, "Midnight Run"), erotic = item(2, "Midnight Lessons"), named = item(3, "Midnight Erotic Tales", votes: 10)
        let merged = SearchMerge.ranked(query: "midnight", lists: [[clean, erotic], [erotic, named], [item(4, "Midnight Express")]])
        XCTAssertEqual(merged.count, 4, "ranked does not drop or cut")

        let keywords: [Int: [String]] = [1: ["heist"], 2: ["Erotic Thriller"], 3: [], 4: []]
        let screen = KeywordScreen()
        let shown = await screen.filter(merged) { keywords[$0.id] }
        XCTAssertEqual(shown.map(\.id).sorted(), [1, 4], "keyword and title rule both drop")
        XCTAssertTrue(screen.isBlocked(MediaRef(type: .movie, id: 2)))
        XCTAssertFalse(shown.contains { AdultContent.hides($0, keywordNames: keywords[$0.id] ?? []) }, "nothing left would be blocked on its page")
    }

    @MainActor
    func testKeywordChecksAreMemoizedRetriedAndFailClosed() async {
        final class Counter: @unchecked Sendable { var calls: [Int: Int] = [:]; let lock = NSLock()
            func hit(_ id: Int) -> Int { lock.lock(); defer { lock.unlock() }; calls[id, default: 0] += 1; return calls[id]! } }
        let counter = Counter()
        let screen = KeywordScreen(concurrency: 6, retryDelay: .milliseconds(1))
        let items = (1...3).map { item($0, "Title \($0)") }
        // 1 answers at once, 2 fails once and then answers, 3 always fails.
        let lookup: @Sendable (MediaRef) async -> [String]? = { ref in
            let n = counter.hit(ref.id)
            if ref.id == 3 || (ref.id == 2 && n == 1) { return nil }
            return []
        }
        let first = await screen.filter(items, lookup: lookup)
        XCTAssertEqual(first.map(\.id), [1, 2], "a title that cannot be checked is left out")
        let before = counter.calls[1]
        _ = await screen.filter(items, lookup: lookup)
        XCTAssertEqual(counter.calls[1], before, "answers are remembered")
    }

    func testEveryRequestAsksForNoAdultResults() {
        let q = AdultContent.requestQuery(["include_adult": "true", "page": "2"], language: "en-US")
        XCTAssertEqual(q["include_adult"], "false")
        XCTAssertEqual(q["language"], "en-US")
        XCTAssertEqual(q["page"], "2")
        XCTAssertEqual(AdultContent.requestQuery(["language": "sv-SE"], language: "en-US")["language"], "sv-SE")
    }

    func testDiscoverExcludesKeywordsOnlyWhenKnown() {
        let none = AdultContent.discoverQuery(["with_genres": "16"], keywordIDs: [])
        XCTAssertEqual(none["include_adult"], "false")
        XCTAssertNil(none["without_keywords"])
        let some = AdultContent.discoverQuery(["with_genres": "16"], keywordIDs: [30, 5, 30, 12])
        XCTAssertEqual(some["without_keywords"], "5|12|30")
        XCTAssertEqual(some["with_genres"], "16")
    }

    func testKeywordListsOfMoviesAndSeries() throws {
        let d = JSONDecoder()
        let movie = try d.decode(KeywordListPayload.self, from: Data(#"{"id":1,"keywords":[{"id":1,"name":"heist"},{"id":2,"name":"Erotica"}]}"#.utf8))
        XCTAssertEqual(movie.names, ["heist", "Erotica"])
        let tv = try d.decode(KeywordListPayload.self, from: Data(#"{"id":1,"results":[{"id":3,"name":"softcore"}]}"#.utf8))
        XCTAssertTrue(AdultContent.isErotic(tv.names))
    }

    func testEroticKeywordNeedsAnExactNameMatch() {
        XCTAssertNil(KeywordCache.choose([(1, "erotic film"), (2, "erotica festival")], query: "erotica", exactOnly: true))
        XCTAssertEqual(KeywordCache.choose([(1, "erotic film"), (2, "Erotica")], query: "erotica", exactOnly: true), 2)
        XCTAssertEqual(KeywordCache.choose([(1, "erotic film")], query: "erotica"), 1, "other rows still take the first result")
    }
}
