import XCTest

/// Parameter building, provider choice, keyword ids, the Top 10 label, watch options and the "Because you liked" ranking.
final class CatalogRowsTests: XCTestCase {
    private func provider(_ id: Int, _ name: String, _ priority: Int = 0) -> ProviderInfo { ProviderInfo(id: id, name: name, priority: priority) }

    func testProvidersAreChosenInThePreferredOrder() {
        let all = [provider(386, "Peacock"), provider(15, "Hulu"), provider(8, "Netflix"), provider(9, "Amazon Prime Video"),
                   provider(119, "Amazon Prime Video with Ads"), provider(337, "Disney Plus"), provider(1899, "Max"), provider(384, "HBO Max"),
                   provider(350, "Apple TV Plus"), provider(531, "Paramount Plus"), provider(2, "Apple TV")]
        let picked = StreamingProviders.pick(from: all)
        // Prime Video is 119: 9 (Amazon Video, rent and buy) is not used while 119 is listed.
        XCTAssertEqual(picked.map(\.id), [8, 119, 337, 350, 1899])
        XCTAssertEqual(StreamingProviders.pick(from: all, limit: 2).map(\.id), [8, 119])
        XCTAssertEqual(StreamingProviders.pick(from: all, limit: 8).map(\.id), [8, 119, 337, 350, 1899, 15, 531, 386])
    }

    func testAlternateIdsStandInAndNamesAreNotRepeated() {
        // 119 is not in this region: 9 stands in. Max 1899 is missing: 384 stands in. A service listed twice under one name counts once.
        let all = [provider(9, "Amazon Prime Video"), provider(384, "Max"), provider(8, "Netflix"), provider(15, "Max")]
        XCTAssertEqual(StreamingProviders.pick(from: all).map(\.id), [8, 9, 384])
        XCTAssertTrue(StreamingProviders.pick(from: []).isEmpty)
    }

    func testTilesAreThePreferredServicesThenTheRest() {
        let all = [provider(2, "Apple TV", 6), provider(9, "Amazon Video", 2), provider(119, "Amazon Prime Video", 3), provider(8, "Netflix", 1),
                   provider(73, "Tubi", 9), provider(350, "Apple TV Plus", 5), provider(15, "Hulu", 4), provider(384, "Max", 8), provider(99, "Zed", 9)]
        // Preferred order first (Prime is 119 and Amazon Video 9 is dropped), then the rest by display priority and name.
        XCTAssertEqual(StreamingProviders.tiles(from: all).map(\.id), [8, 119, 350, 384, 15, 2, 73, 99])
        // 9 stands in for Prime only when 119 is missing.
        XCTAssertEqual(StreamingProviders.tiles(from: all.filter { $0.id != 119 }).map(\.id), [8, 9, 350, 384, 15, 2, 73, 99])
        let many = (100...200).map { provider($0, "S\($0)", $0) }
        XCTAssertEqual(StreamingProviders.tiles(from: many).count, 30)
        XCTAssertTrue(StreamingProviders.tiles(from: []).isEmpty)
    }

    func testSearchTextFindsServices() {
        let tiles = StreamingProviders.tiles(from: [provider(8, "Netflix", 1), provider(119, "Amazon Prime Video", 3), provider(337, "Disney Plus", 4),
                                                    provider(1899, "Max", 5), provider(350, "Apple TV Plus", 6), provider(15, "Hulu", 7),
                                                    provider(531, "Paramount Plus", 8), provider(386, "Peacock", 9), provider(2, "Apple TV", 10)])
        func ids(_ q: String) -> [Int] { StreamingProviders.matching(q, in: tiles).map(\.id) }
        XCTAssertEqual(ids("prime"), [119])
        XCTAssertEqual(ids("Amazon"), [119])
        XCTAssertEqual(ids("netflix"), [8])
        XCTAssertEqual(ids("disney"), [337])
        XCTAssertEqual(ids("apple"), [350, 2])
        XCTAssertEqual(ids("hbo"), [1899])
        XCTAssertEqual(ids("max"), [1899])
        XCTAssertEqual(ids("hbo max"), [1899])
        XCTAssertEqual(ids("hulu"), [15])
        XCTAssertEqual(ids("paramount"), [531])
        XCTAssertEqual(ids("PEACOCK"), [386])
        // The text may be longer than the name; short or unrelated text finds nothing.
        XCTAssertEqual(ids("netflix originals"), [8])
        XCTAssertTrue(ids("tv").isEmpty)
        XCTAssertTrue(ids("batman").isEmpty)
        XCTAssertTrue(ids("").isEmpty)
    }

    func testFilterListIsByDisplayPriority() {
        let sorted = StreamingProviders.sortedForFilter([provider(3, "C", 5), provider(1, "A", 1), provider(2, "B", 1), provider(1, "A", 1)])
        XCTAssertEqual(sorted.map(\.id), [1, 2, 3])
    }

    func testDiscoverParameters() {
        XCTAssertEqual(CatalogParams.popularOn(8, region: "SE"), ["with_watch_providers": "8", "watch_region": "SE", "with_watch_monetization_types": "flatrate|free|ads",
                                                                  "sort_by": "popularity.desc", "vote_count.gte": "50"])
        XCTAssertEqual(CatalogParams.keyword(42, tv: false), ["with_keywords": "42", "sort_by": "popularity.desc", "vote_count.gte": "100"])
        XCTAssertEqual(CatalogParams.keyword(42, tv: true)["vote_count.gte"], "50")
        XCTAssertEqual(CatalogParams.criticallyAcclaimed(tv: false), ["vote_average.gte": "8", "vote_count.gte": "5000", "sort_by": "vote_average.desc"])
        XCTAssertEqual(CatalogParams.criticallyAcclaimed(tv: true)["vote_count.gte"], "1000")
        XCTAssertEqual(CatalogParams.fanFavourites, ["sort_by": "vote_count.desc", "vote_average.gte": "7"])
        XCTAssertEqual(CatalogParams.hiddenGems, ["vote_average.gte": "7.5", "vote_count.gte": "300", "vote_count.lte": "2500", "sort_by": "vote_average.desc"])
        XCTAssertEqual(CatalogParams.people(7)["with_people"], "7")
        XCTAssertEqual(CatalogParams.people(7)["vote_count.gte"], "100")
        XCTAssertEqual(CatalogParams.topTenTV(region: "US"), ["watch_region": "US", "with_watch_monetization_types": "flatrate", "sort_by": "popularity.desc"])
        XCTAssertEqual(CatalogParams.streamingOn(119, region: "US"), ["with_watch_providers": "119", "watch_region": "US", "with_watch_monetization_types": "flatrate|free|ads"])
    }

    func testDecadeRanges() {
        XCTAssertEqual(Decade.all.map(\.title), ["The 2010s", "The 2000s", "The 90s", "The 80s", "The 70s"])
        let movie = CatalogParams.decade(Decade.all[2], tv: false)
        XCTAssertEqual(movie["primary_release_date.gte"], "1990-01-01")
        XCTAssertEqual(movie["primary_release_date.lte"], "1999-12-31")
        XCTAssertEqual(movie["vote_count.gte"], "500")
        XCTAssertNil(movie["first_air_date.gte"])
        let tv = CatalogParams.decade(Decade.all[0], tv: true)
        XCTAssertEqual(tv["first_air_date.gte"], "2010-01-01")
        XCTAssertEqual(tv["first_air_date.lte"], "2019-12-31")
        XCTAssertEqual(tv["vote_count.gte"], "200")
        XCTAssertEqual(tv["sort_by"], "popularity.desc")
    }

    func testMoodRowsAndTheHomeTwo() {
        XCTAssertEqual(MoodRow.all.count, 10)
        XCTAssertEqual(MoodRow.all.first { $0.title == "Dystopian Future" }?.query, "dystopia")
        XCTAssertEqual(MoodRow.all.first { $0.title == "Based on a True Story" }?.query, "based on true story")
        XCTAssertEqual(MoodRow.home.map(\.title), ["Time Travel", "Based on a True Story"])
    }

    func testTopTenLabelUsesTheCountryName() {
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(Top10Label.title(region: "US", locale: en), "Top 10 in United States")
        XCTAssertEqual(Top10Label.title(region: "se", locale: en), "Top 10 in Sweden")
        XCTAssertEqual(Top10Label.title(region: "", locale: en), "Top 10 in United States")
        XCTAssertEqual(Top10Label.title(region: "ZZ", locale: en), "Top 10 in Unknown Region")
    }

    // MARK: Keywords

    private func freshDefaults() -> UserDefaults {
        let name = "cf.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    func testKeywordChoiceAndCache() async {
        XCTAssertEqual(KeywordCache.choose([(1, "time travel paradox"), (2, "Time Travel"), (3, "time travelers")], query: "time travel"), 2)
        XCTAssertEqual(KeywordCache.choose([(5, "heist film"), (6, "bank heist")], query: "heist"), 5)
        XCTAssertNil(KeywordCache.choose([], query: "x"))

        let cache = KeywordCache(freshDefaults())
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var searches = 0
        func search(_ q: String) async -> [(id: Int, name: String)] { searches += 1; return [(9, "Heist")] }
        let first = await cache.resolve("heist", now: start, search: search)
        XCTAssertEqual(first, 9)
        let second = await cache.resolve("Heist", now: start.addingTimeInterval(29 * 86400), search: search)
        XCTAssertEqual(second, 9)
        XCTAssertEqual(searches, 1, "kept for 30 days")
        let third = await cache.resolve("heist", now: start.addingTimeInterval(31 * 86400), search: search)
        XCTAssertEqual(third, 9)
        XCTAssertEqual(searches, 2, "searched again after 30 days")
    }

    func testUnknownKeywordIsNotCached() async {
        let cache = KeywordCache(freshDefaults())
        var searches = 0
        func none(_ q: String) async -> [(id: Int, name: String)] { searches += 1; return [] }
        let a = await cache.resolve("zzz", search: none)
        let b = await cache.resolve("zzz", search: none)
        XCTAssertNil(a)
        XCTAssertNil(b)
        XCTAssertEqual(searches, 2)
    }

    // MARK: Provider list

    func testProviderListPayload() throws {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        let p = try d.decode(ProviderListPayload.self, from: Data(#"{"results":[{"provider_id":8,"provider_name":"Netflix","logo_path":"/n.jpg","display_priority":3},{"provider_id":9,"provider_name":"Prime"}]}"#.utf8))
        XCTAssertEqual(p.providers.map(\.id), [8, 9])
        XCTAssertEqual(p.providers[0].priority, 3)
        XCTAssertEqual(p.providers[1].priority, 999)
    }

    // MARK: Because you liked

    private func lead(_ id: Int, director: Bool = false) -> Lead { Lead(id: id, name: "P\(id)", isDirector: director) }

    func testPeopleInSeveralTitlesComeFirst() {
        // Most recent title first. 10 directed two of them, 20 acts in two, 30 only in the latest.
        let titles: [[Lead]] = [[lead(30, director: true), lead(20), lead(11)], [lead(10, director: true), lead(20)], [lead(10, director: true), lead(12)]]
        let ranked = PersonRanking.rank(titles)
        XCTAssertEqual(ranked.prefix(2).map(\.lead.id), [20, 10], "both are in two titles: the one in the more recent title first")
        XCTAssertEqual(ranked[0].titles, [0, 1])
        // Then each title's director and lead actor, newest title first, skipping people already listed.
        XCTAssertEqual(ranked.map(\.lead.id), [20, 10, 30, 12])
    }

    func testFallsBackToTheMostRecentTitlesDirectorAndLead() {
        let titles: [[Lead]] = [[lead(1, director: true), lead(2), lead(3)], [lead(4, director: true), lead(5)]]
        XCTAssertEqual(PersonRanking.rank(titles).map(\.lead.id), [1, 2, 4, 5])
    }

    func testExcludedPeopleAreNeverListed() {
        let titles: [[Lead]] = [[lead(1, director: true), lead(2)], [lead(1, director: true), lead(3)]]
        XCTAssertEqual(PersonRanking.rank(titles, excluded: [1]).map(\.lead.id), [2, 3])
        XCTAssertTrue(PersonRanking.rank([]).isEmpty)
    }
}
