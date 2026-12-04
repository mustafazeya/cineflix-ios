import Foundation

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
        return dir.appendingPathComponent("titles-\(Self.version)-\(language).json")
    }

    /// Bumped when the rules for what the list may hold change, so a list saved by an older version is not used. The adult filter
    /// came in with version 2; the list saved before it could hold titles that must not be shown.
    private static let version = "v2"

    private func removeOldFiles() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names where name.hasPrefix("titles-") && name.hasSuffix(".json") && !name.hasPrefix("titles-\(Self.version)-") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    func items(_ tmdb: TMDB) async -> [MediaItem] {
        if let cached { return cached }
        removeOldFiles()
        let url = file(tmdb.language)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), let modified = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < maxAge,
           let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([MediaItem].self, from: data), !saved.isEmpty {
            let list = AdultContent.visible(saved)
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
            return AdultContent.visible(all).filter { seen.insert("\($0.type.rawValue):\($0.id)").inserted }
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
