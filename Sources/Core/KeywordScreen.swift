import Foundation

/// Checks titles against the erotic keywords for lists. A title is looked up once per session and the answer is remembered; the lookups of
/// all lists together run a few at a time; a lookup that fails is tried once more, and a title that still cannot be checked is left out
/// (so nothing passes a list and is then blocked on its page).
@MainActor
final class KeywordScreen {
    private var flagged: [MediaRef: Bool] = [:]
    private var pending: [MediaRef: Task<Bool?, Never>] = [:]
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let concurrency: Int
    private let retryDelay: Duration

    init(concurrency: Int = 6, retryDelay: Duration = .milliseconds(400)) {
        self.concurrency = concurrency
        self.retryDelay = retryDelay
    }

    /// True when a check found the title adult or erotic.
    func isBlocked(_ ref: MediaRef) -> Bool { flagged[ref] == true }

    /// Remembers the outcome of a check that came with a title's own details.
    func record(_ ref: MediaRef, blocked: Bool) { flagged[ref] = blocked }

    /// The items the title page would show, in order. `lookup` gives a title's keyword names, nil when the request fails.
    func filter(_ items: [MediaItem], lookup: @escaping @Sendable (MediaRef) async -> [String]?) async -> [MediaItem] {
        let candidates = items.filter { !AdultContent.hides($0) }
        var seen = Set<MediaRef>()
        let tasks = candidates.map(\.ref).filter { flagged[$0] == nil && seen.insert($0).inserted }.map { task(for: $0, lookup) }
        for t in tasks { _ = await t.value }
        return candidates.filter { flagged[$0.ref] == false }
    }

    private func task(for ref: MediaRef, _ lookup: @escaping @Sendable (MediaRef) async -> [String]?) -> Task<Bool?, Never> {
        if let existing = pending[ref] { return existing }
        let t = Task { [self] () -> Bool? in
            await acquire()
            var names = await lookup(ref)
            if names == nil {
                try? await Task.sleep(for: retryDelay)
                names = await lookup(ref)
            }
            release()
            let result = names.map(AdultContent.isErotic)
            if let result { flagged[ref] = result }
            pending[ref] = nil
            return result
        }
        pending[ref] = t
        return t
    }

    private func acquire() async {
        if running < concurrency { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }
}

/// Merging and ranking of search results: everything found (the typed text, its corrections, the local title list) by how close the
/// title is to the typed text.
nonisolated enum SearchMerge {
    static let limit = 40
    /// How many of the best titles are checked, a few more than are shown so dropped ones can be replaced.
    static var checkCount: Int { limit * 3 / 2 }

    /// The distinct titles that are close enough, best first. Equal scores: the more popular first. Not cut.
    static func ranked(query: String, lists: [[MediaItem]]) -> [MediaItem] {
        var seen = Set<MediaRef>()
        var scored: [(item: MediaItem, score: Double)] = []
        for item in lists.flatMap({ $0 }) where seen.insert(item.ref).inserted {
            let score = SmartSearch.similarity(query, item.title)
            if score >= 0.6 { scored.append((item, score)) }
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.item.popularity > $1.item.popularity }
        return scored.map(\.item)
    }
}
