import Foundation

/// Forgiving search. TMDB only matches words that start exactly as typed, so a typo ("avangers"), a swapped letter ("inceptoin")
/// or a half-remembered word finds nothing. This builds likely corrections of the typed text, which are searched too, and ranks
/// every candidate by how close its title is to what was typed. The TV app does the same.
enum SmartSearch {
    static let maxVariants = 24
    private static let vowels = Array("aeiou")

    static func norm(_ s: String) -> String {
        let folded = s.lowercased().replacingOccurrences(of: "&", with: " and ").folding(options: .diacriticInsensitive, locale: nil)
        let kept = folded.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    static func lev(_ a: [Character], _ b: [Character]) -> Int {
        if a == b { return 0 }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    static func ratio(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        let n = max(x.count, y.count)
        return n == 0 ? 1 : 1 - Double(lev(x, y)) / Double(n)
    }

    /// 0...1: how well a title matches the typed text. A title that starts with the text, or has it as a word, is a full match.
    static func similarity(_ query: String, _ title: String) -> Double {
        let q = norm(query), t = norm(title)
        if q.isEmpty || t.isEmpty { return 0 }
        if t == q || t.hasPrefix(q) { return 1 }
        if (" " + t + " ").contains(" " + q) { return 0.95 }
        var best = ratio(q, t)
        // Someone typing the beginning of a title with a slip in it.
        if t.count > q.count { best = max(best, 0.95 * ratio(q, String(t.prefix(q.count)))) }
        // Each typed word against the closest word of the title.
        let qw = q.split(separator: " ").map(String.init), tw = t.split(separator: " ").map(String.init)
        var sum = 0.0
        for w in qw {
            var top = 0.0
            for x in tw {
                top = max(top, ratio(w, x))
                if x.count > w.count { top = max(top, 0.95 * ratio(w, String(x.prefix(w.count)))) }
            }
            sum += top
        }
        return max(best, 0.9 * (sum / Double(max(qw.count, 1))))
    }

    /// Likely corrections of one word: swapped neighbours, another vowel, a letter fewer, a doubled or an added letter, a shorter start.
    /// One of each kind in turn, so a small budget still tries every kind of slip.
    private static func wordVariants(_ word: String) -> [String] {
        let w = Array(word)
        func make(_ chars: [Character]) -> String { String(chars) }
        var swaps: [String] = [], vowelSubs: [String] = [], fewer: [String] = [], doubles: [String] = [], adds: [String] = [], starts: [String] = []
        if w.count > 1 {
            for i in 0..<(w.count - 1) where w[i] != w[i + 1] { var c = w; c.swapAt(i, i + 1); swaps.append(make(c)) }
        }
        // The first letter is rarely the slip.
        for i in 1..<max(w.count, 1) where vowels.contains(w[i]) {
            for v in vowels where v != w[i] { var c = w; c[i] = v; vowelSubs.append(make(c)) }
        }
        for i in 1..<max(w.count, 1) { var c = w; c.remove(at: i); fewer.append(make(c)) }
        for i in 1...max(w.count, 1) where i <= w.count {
            var c = w; c.insert(w[i - 1], at: i); doubles.append(make(c))
        }
        for letter in "hcieaorlkn" {
            for i in 1...max(w.count, 1) where i <= w.count { var c = w; c.insert(letter, at: i); adds.append(make(c)) }
        }
        let floor = max(w.count <= 3 ? 2 : 3, w.count - 3)
        if w.count - 1 >= floor { for keep in stride(from: w.count - 1, through: floor, by: -1) { starts.append(make(Array(w.prefix(keep)))) } }

        let lists = [swaps, vowelSubs, fewer, doubles, adds, starts]
        var out: [String] = []
        var n = 0
        while lists.contains(where: { n < $0.count }) {
            for l in lists where n < l.count { out.append(l[n]) }
            n += 1
        }
        return out
    }

    /// Other texts worth searching for the typed one, best guesses first.
    static func variants(_ query: String) -> [String] {
        let q = norm(query)
        let words = q.isEmpty ? [] : q.split(separator: " ").map(String.init)
        var out: [String] = []
        var seen: Set<String> = [q]
        func add(_ s: String) {
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.count >= 2, seen.insert(t).inserted { out.append(t) }
        }
        // The word being typed (the last) first, then the longest of the others: any of them may hold the slip.
        let order = words.indices.filter { words[$0].count >= 3 }.sorted {
            let a = $0 == words.count - 1, b = $1 == words.count - 1
            return a != b ? a : words[$0].count > words[$1].count
        }
        let perWord = order.map { i in
            wordVariants(words[i]).map { v in (Array(words[..<i]) + [v] + Array(words[(i + 1)...])).joined(separator: " ") }
        }
        // A long word on its own often finds the title ("money" for "money hest"); the ranking then sorts out the rest.
        if words.count > 1 {
            for w in words.sorted(by: { $0.count > $1.count }) where w.count >= 4 { add(w) }
            add(words.dropLast().joined(separator: " "))
        }
        var n = 0
        while perWord.contains(where: { n < $0.count }) {
            for l in perWord where n < l.count { add(l[n]) }
            n += 1
        }
        return Array(out.prefix(maxVariants))
    }
}

/// Popular and top rated titles, kept on the phone for a week. Searching them locally finds titles that were typed with a slip
/// TMDB's own search cannot read, such as a missing letter.
actor TitlePool {
    static let shared = TitlePool()
    private var cached: [MediaItem]?
    private var loading: Task<[MediaItem], Never>?
    private let pages = 15
    private let maxAge: TimeInterval = 7 * 86400

    private func file(_ language: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("titles-\(language).json")
    }

    func items(_ tmdb: TMDB) async -> [MediaItem] {
        if let cached { return cached }
        let url = file(tmdb.language)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), let modified = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < maxAge,
           let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([MediaItem].self, from: data), !list.isEmpty {
            cached = list
            return list
        }
        if let loading { return await loading.value }
        let task = Task { () -> [MediaItem] in
            var all: [MediaItem] = []
            await withTaskGroup(of: [MediaItem].self) { group in
                for type in [MediaType.movie, .tv] {
                    for kind in ["popular", "top_rated"] {
                        for page in 1...pages { group.addTask { await tmdb.rawList(type, kind, page: page) } }
                    }
                }
                for await part in group { all.append(contentsOf: part) }
            }
            var seen = Set<String>()
            return all.filter { seen.insert("\($0.type.rawValue):\($0.id)").inserted }
        }
        loading = task
        let list = await task.value
        loading = nil
        if !list.isEmpty {
            cached = list
            if let data = try? JSONEncoder().encode(list) { try? data.write(to: url, options: .atomic) }
        }
        return list
    }

    /// Loads the list in the background so the first misspelt search is as quick as the rest.
    func warm(_ tmdb: TMDB) async { _ = await items(tmdb) }
}
