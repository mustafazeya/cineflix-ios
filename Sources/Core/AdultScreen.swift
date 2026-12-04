import Foundation

/// Keeps erotic titles out of lists. Holds the TMDB ids of the erotic keywords (resolved once per launch in the background, and kept
/// for 30 days) and, through `KeywordScreen`, the result of each title's keyword check for the session.
final class AdultScreen {
    static let shared = AdultScreen()

    /// How long a list waits for the keyword ids before it goes without them.
    static let maxWait: Duration = .milliseconds(1500)
    private static let retryAfter: TimeInterval = 300

    private var ids: [String: Int] = [:]
    private var resolving: Task<Void, Never>?
    private var lastAttempt: Date?
    private let cache = KeywordCache()
    private let screen = KeywordScreen()

    /// The ids known so far.
    var keywordIDs: [Int] { Array(ids.values) }

    /// Starts resolving the keyword names (from the cache first) when that has not been done, or failed a while ago.
    func start(_ tmdb: TMDB) {
        guard resolving == nil, !tmdb.token.isEmpty, ids.count < AdultContent.keywordNames.count else { return }
        if let lastAttempt, Date().timeIntervalSince(lastAttempt) < Self.retryAfter { return }
        lastAttempt = Date()
        for name in AdultContent.keywordNames where ids[name] == nil {
            if let id = cache.id(for: name) { ids[name] = id }
        }
        let missing = AdultContent.keywordNames.filter { ids[$0] == nil }
        guard !missing.isEmpty else { return }
        resolving = Task {
            await withTaskGroup(of: (String, Int?).self) { group in
                for name in missing { group.addTask { (name, await tmdb.eroticKeywordID(name)) } }
                for await (name, id) in group { if let id { ids[name] = id } }
            }
            resolving = nil
        }
    }

    /// The ids for a discover request: waits at most `maxWait` for the lookup, then uses what is known.
    func idsForDiscover(_ tmdb: TMDB) async -> [Int] {
        start(tmdb)
        let deadline = ContinuousClock.now + Self.maxWait
        while resolving != nil, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(40))
        }
        return keywordIDs
    }

    /// True when a check this session found the title adult or erotic.
    func isBlocked(_ ref: MediaRef) -> Bool { screen.isBlocked(ref) }

    /// Remembers the outcome of a check that came with a title's own details.
    func record(_ ref: MediaRef, blocked: Bool) { screen.record(ref, blocked: blocked) }

    /// Keeps the items the title page would show: not adult, not named like an erotic title, no erotic keyword. Titles that cannot be
    /// checked are left out.
    func filter(_ items: [MediaItem], tmdb: TMDB) async -> [MediaItem] {
        await screen.filter(items) { ref in await tmdb.keywordNames(ref) }
    }
}
