import Foundation
import Observation

/// One saved media server. The one that is active also fills the plain `streamBase`, `catalogBase`, `serverToken` and `streamType` settings.
/// The same shape is shared through the account, so the TV and the phones see the same list.
struct ServerProfile: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var streamBase = ""
    /// Added after the title part of the stream address, as typed.
    var streamSuffix = ""
    /// Optional patterns that replace the default title part. They may use {id}, {season} and {episode}.
    var moviePath = ""
    var tvPath = ""
    var catalogBase = ""
    var token = ""
    var streamType: StreamType = .auto

    init(id: String = UUID().uuidString, name: String, streamBase: String = "", streamSuffix: String = "", moviePath: String = "", tvPath: String = "", catalogBase: String = "", token: String = "", streamType: StreamType = .auto) {
        self.id = id; self.name = name; self.streamBase = streamBase; self.streamSuffix = streamSuffix
        self.moviePath = moviePath; self.tvPath = tvPath
        self.catalogBase = catalogBase; self.token = token; self.streamType = streamType
    }

    // Lists saved before the suffix existed have no such field.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        streamBase = try c.decodeIfPresent(String.self, forKey: .streamBase) ?? ""
        streamSuffix = try c.decodeIfPresent(String.self, forKey: .streamSuffix) ?? ""
        moviePath = try c.decodeIfPresent(String.self, forKey: .moviePath) ?? ""
        tvPath = try c.decodeIfPresent(String.self, forKey: .tvPath) ?? ""
        catalogBase = try c.decodeIfPresent(String.self, forKey: .catalogBase) ?? ""
        token = try c.decodeIfPresent(String.self, forKey: .token) ?? ""
        streamType = try c.decodeIfPresent(StreamType.self, forKey: .streamType) ?? .auto
    }
}

/// User settings. Values saved in the app always win over the bundled defaults (Info.plist / Secrets.xcconfig).
@Observable
final class AppSettings {
    static let defaultTrailerPage = "https://www.zeyamustafa.online/movies/trailer.html"

    private let defaults = UserDefaults.standard
    private static let bundledToken = (Bundle.main.object(forInfoDictionaryKey: "TMDBToken") as? String) ?? ""
    private static let bundledSubDL = (Bundle.main.object(forInfoDictionaryKey: "SubDLKey") as? String) ?? ""
    private static let bundledSync = (Bundle.main.object(forInfoDictionaryKey: "SyncServer") as? String) ?? ""
    /// Lets phones create an account without typing anything. It only opens sign-up on your own sync server.
    let syncSignupCode: String = (Bundle.main.object(forInfoDictionaryKey: "SyncSignupCode") as? String) ?? ""

    var tmdbToken: String { didSet { save("tmdbToken", tmdbToken) } }
    var language: String { didSet { save("language", language) } }
    var region: String { didSet { save("region", region) } }
    var streamBase: String { didSet { save("streamBase", streamBase); storeInActive() } }
    var streamSuffix: String { didSet { save("streamSuffix", streamSuffix); storeInActive() } }
    var moviePath: String { didSet { save("moviePath", moviePath); storeInActive() } }
    var tvPath: String { didSet { save("tvPath", tvPath); storeInActive() } }
    var catalogBase: String { didSet { save("catalogBase", catalogBase); storeInActive() } }
    var serverToken: String { didSet { save("serverToken", serverToken); storeInActive() } }
    var streamType: StreamType { didSet { save("streamType", streamType.rawValue); storeInActive() } }
    /// Every media server you added. Kept on this device only.
    private(set) var servers: [ServerProfile] { didSet { saveServers() } }
    private(set) var activeServerID: String? { didSet { defaults.set(activeServerID, forKey: "cf.activeServer") } }
    /// The version of the list that this device last got from, or sent to, the account. It is the server's own time, never this phone's clock.
    private(set) var serversUpdatedAt: Double
    /// An edit made here that has not been sent yet. It wins over what the account has.
    private(set) var serversDirty: Bool
    /// Called after a local change to the servers, so the sync layer can send them.
    @ObservationIgnored var onServersChanged: (() -> Void)?
    @ObservationIgnored private var applyingRemote = false
    var trailerPage: String { didSet { save("trailerPage", trailerPage) } }
    var subdlKey: String { didSet { save("subdlKey", subdlKey) } }
    var subLangs: String { didSet { save("subLangs", subLangs) } }
    var syncServer: String { didSet { save("syncServer", syncServer) } }
    var hideWatched: Bool { didSet { defaults.set(hideWatched, forKey: "cf.hideWatched") } }
    /// Play the next episode by itself after a short countdown. Per device.
    var autoplayNext: Bool { didSet { defaults.set(autoplayNext, forKey: "cf.autoplayNext") } }
    /// Play a short muted clip of the trailer behind the Home hero and the details page. Per device.
    var previews: Bool { didSet { defaults.set(previews, forKey: "cf.previews") } }
    /// Set by the sync layer while a kids profile is active. Not saved: it follows the profile.
    var kidsPolicy: KidsPolicy?

    init() {
        let defaults = UserDefaults.standard
        func value(_ key: String, _ fallback: String) -> String { defaults.string(forKey: "cf." + key) ?? fallback }
        tmdbToken = value("tmdbToken", Self.bundledToken)
        language = value("language", "en-US")
        region = value("region", "")
        streamBase = value("streamBase", "")
        streamSuffix = value("streamSuffix", "")
        moviePath = value("moviePath", "")
        tvPath = value("tvPath", "")
        catalogBase = value("catalogBase", "")
        serverToken = value("serverToken", "")
        streamType = StreamType(rawValue: value("streamType", "auto")) ?? .auto
        trailerPage = value("trailerPage", Self.defaultTrailerPage)
        subdlKey = value("subdlKey", Self.bundledSubDL)
        subLangs = value("subLangs", "EN")
        syncServer = value("syncServer", Self.bundledSync)
        hideWatched = defaults.object(forKey: "cf.hideWatched") as? Bool ?? true
        autoplayNext = defaults.object(forKey: "cf.autoplayNext") as? Bool ?? true
        // A launch argument (-cf.previews NO) is text, so it is read through bool(forKey:).
        previews = defaults.object(forKey: "cf.previews") == nil ? true : defaults.bool(forKey: "cf.previews")

        // UI tests pass -cf.resetServers YES to start without saved servers.
        if defaults.bool(forKey: "cf.resetServers") { for key in ["cf.servers", "cf.activeServer", "cf.serversAt", "cf.serversDirty"] { defaults.removeObject(forKey: key) } }
        // UI tests pass -cf.testServers "id|name|streamBase|type;id|name|streamBase|type" (the first is the active one).
        // (Launch arguments that look like JSON are read as property lists, hence this plain format.)
        let testList: [ServerProfile] = (defaults.string(forKey: "cf.testServers") ?? "").split(separator: ";").compactMap { entry in
            let f = entry.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 4 else { return nil }
            return ServerProfile(id: f[0], name: f[1], streamBase: f[2], streamType: StreamType(rawValue: f[3]) ?? .auto)
        }
        if let first = testList.first, let json = try? JSONEncoder().encode(testList) {
            defaults.set(json, forKey: "cf.servers")
            defaults.set(first.id, forKey: "cf.activeServer")
            for key in ["cf.serversAt", "cf.serversDirty"] { defaults.removeObject(forKey: key) }
            streamBase = first.streamBase; streamSuffix = first.streamSuffix; moviePath = first.moviePath; tvPath = first.tvPath; catalogBase = first.catalogBase; serverToken = first.token; streamType = first.streamType
        }
        let saved = defaults.data(forKey: "cf.servers").flatMap { try? JSONDecoder().decode([ServerProfile].self, from: $0) } ?? []
        serversUpdatedAt = defaults.double(forKey: "cf.serversAt")
        serversDirty = defaults.bool(forKey: "cf.serversDirty")
        servers = saved
        activeServerID = defaults.string(forKey: "cf.activeServer")
        if servers.isEmpty {
            // The single server of earlier versions becomes the first entry.
            let first = ServerProfile(id: "main", name: "My server", streamBase: streamBase, streamSuffix: streamSuffix, moviePath: moviePath, tvPath: tvPath, catalogBase: catalogBase, token: serverToken, streamType: streamType)
            servers = [first]
            activeServerID = first.id
        } else if !servers.contains(where: { $0.id == activeServerID }) {
            activeServerID = servers[0].id
        }
    }

    private func saveServers() {
        if let data = try? JSONEncoder().encode(servers) { defaults.set(data, forKey: "cf.servers") }
    }

    private var activeIndex: Int? { servers.firstIndex { $0.id == activeServerID } }

    var activeServerName: String { activeIndex.map { servers[$0].name } ?? "" }

    /// Keeps the active entry of the list in step with the fields being edited.
    private func storeInActive() {
        guard let i = activeIndex else { return }
        var item = servers[i]
        item.streamBase = streamBase; item.streamSuffix = streamSuffix; item.moviePath = moviePath; item.tvPath = tvPath; item.catalogBase = catalogBase; item.token = serverToken; item.streamType = streamType
        if item != servers[i] { servers[i] = item; serversEdited() }
    }

    private func serversEdited() {
        guard !applyingRemote else { return }
        serversDirty = true
        defaults.set(true, forKey: "cf.serversDirty")
        onServersChanged?()
    }

    var hasCustomServers: Bool { serversUpdatedAt > 0 || serversDirty || servers.contains { !$0.streamBase.isEmpty || !$0.catalogBase.isEmpty } }

    /// What is shared through the account: the servers in priority order and the active one.
    func serversDoc() -> SyncAPI.ServersDoc {
        SyncAPI.ServersDoc(list: servers, active: activeServerID ?? servers.first?.id ?? "", updatedAt: serversUpdatedAt > 0 ? serversUpdatedAt : Date().timeIntervalSince1970 * 1000)
    }

    /// The account has this version now. An edit made while it was on its way stays marked and goes out next time.
    func markServersSent(_ sent: SyncAPI.ServersDoc, version: Double) {
        serversUpdatedAt = version
        defaults.set(version, forKey: "cf.serversAt")
        let current = serversDoc()
        serversDirty = current.list != sent.list || current.active != sent.active
        defaults.set(serversDirty, forKey: "cf.serversDirty")
    }

    /// A newer list from another device replaces this one.
    func applyRemoteServers(_ doc: SyncAPI.ServersDoc) {
        guard !doc.list.isEmpty else { return }
        applyingRemote = true
        defer { applyingRemote = false }
        servers = doc.list
        let active = doc.list.first { $0.id == doc.active } ?? doc.list[0]
        activeServerID = active.id
        streamBase = active.streamBase; streamSuffix = active.streamSuffix; moviePath = active.moviePath; tvPath = active.tvPath; catalogBase = active.catalogBase; serverToken = active.token; streamType = active.streamType
        serversUpdatedAt = doc.updatedAt
        defaults.set(doc.updatedAt, forKey: "cf.serversAt")
        serversDirty = false
        defaults.set(false, forKey: "cf.serversDirty")
    }

    /// Drag and drop in the list. The order is the priority.
    func moveServers(from source: IndexSet, to destination: Int) {
        servers.move(fromOffsets: source, toOffset: destination)
        serversEdited()
    }

    /// Moves a server up (-1) or down (+1) the list. The list order is the priority.
    func moveServer(_ id: String, by step: Int) {
        guard let i = servers.firstIndex(where: { $0.id == id }), servers.indices.contains(i + step) else { return }
        servers.swapAt(i, i + step)
        serversEdited()
    }

    /// A client for one saved server (used to fall back to it).
    func mediaServer(_ p: ServerProfile) -> MediaServer {
        MediaServer(streamBase: p.streamBase, streamSuffix: p.streamSuffix, moviePath: p.moviePath, tvPath: p.tvPath, catalogBase: p.catalogBase, token: p.token, streamType: p.streamType)
    }

    /// The first saved server, in priority order, that is set up and has not been tried yet.
    func nextServer(excluding tried: [String]) -> ServerProfile? {
        servers.first { !tried.contains($0.id) && (!$0.streamBase.isEmpty || !$0.catalogBase.isEmpty) }
    }

    func selectServer(_ id: String) {
        guard id != activeServerID, let item = servers.first(where: { $0.id == id }) else { return }
        activeServerID = id
        streamBase = item.streamBase; streamSuffix = item.streamSuffix; moviePath = item.moviePath; tvPath = item.tvPath; catalogBase = item.catalogBase; serverToken = item.token; streamType = item.streamType
        serversEdited()
    }

    /// A new, empty server that becomes the active one, ready to be filled in.
    func addServer() {
        // A new server starts with the type of the one in use: servers of one person usually work alike.
        let item = ServerProfile(name: "Server \(servers.count + 1)", streamType: streamType)
        servers.append(item)
        serversEdited()
        selectServer(item.id)
    }

    func renameActiveServer(_ name: String) {
        if let i = activeIndex, servers[i].name != name { servers[i].name = name; serversEdited() }
    }

    func removeServer(_ id: String) {
        guard servers.count > 1, let i = servers.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = id == activeServerID
        servers.remove(at: i)
        serversEdited()
        if wasActive { activeServerID = nil; selectServer(servers[0].id) }
    }

    private func save(_ key: String, _ value: String) { defaults.set(value, forKey: "cf." + key) }

    var tmdb: TMDB { TMDB(token: tmdbToken.trimmingCharacters(in: .whitespacesAndNewlines), language: language, region: region, kids: kidsPolicy) }
    var server: MediaServer { MediaServer(streamBase: streamBase, streamSuffix: streamSuffix, moviePath: moviePath, tvPath: tvPath, catalogBase: catalogBase, token: serverToken, streamType: streamType) }
    var hasTMDB: Bool { !tmdbToken.trimmingCharacters(in: .whitespaces).isEmpty }
    var hasSubDL: Bool { !subdlKey.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Availability from the media server's optional /catalog, plus genre names for meta lines.
@Observable
final class CatalogState {
    private(set) var available: Set<String>?
    private(set) var recent: [CatalogEntry] = []
    private(set) var genreNames: [Int: String] = [:]
    private var lastRefresh: Date?

    /// true / false when the server publishes a catalog, nil when unknown.
    func has(_ ref: MediaRef) -> Bool? {
        available.map { $0.contains(ref.key) }
    }

    func refresh(_ settings: AppSettings, force: Bool = false) async {
        if !force, let last = lastRefresh, Date().timeIntervalSince(last) < 600 { return }
        lastRefresh = Date()
        if let items = await settings.server.catalog() {
            available = Set(items.map(\.ref.key))
            recent = items
        } else {
            available = nil
            recent = []
        }
    }

    func loadGenres(_ tmdb: TMDB) async {
        guard genreNames.isEmpty else { return }
        async let m = try? tmdb.genres(.movie)
        async let t = try? tmdb.genres(.tv)
        var map: [Int: String] = [:]
        for g in (await m ?? []) + (await t ?? []) { map[g.id] = g.name }
        genreNames = map
    }

    func genres(_ item: MediaItem, max: Int = 3) -> [String] {
        Array(item.genreIDs.compactMap { genreNames[$0] }.prefix(max))
    }
}


extension AppSettings {
    /// Pages from these hosts belong to servers set to "Embed page, shown inside a frame": they are put in a frame instead of opened on their own.
    func showsInFrame(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        if EmbedHosts.contains(url) { return true }
        return servers.contains { server in
            guard server.streamType == .frame else { return false }
            return [server.streamBase, server.moviePath, server.tvPath].contains { URL(string: $0.trimmingCharacters(in: .whitespaces))?.host()?.lowercased() == host }
        }
    }
}
