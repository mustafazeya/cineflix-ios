import SwiftUI

struct SearchView: View {
    /// Kept by the root view so the query survives switching tabs.
    @Binding var query: String
    @Environment(AppSettings.self) private var settings
    @State private var results: [MediaItem] = []
    @State private var trending: [MediaItem] = []
    @State private var searching = false
    /// Collections whose name matches, asked for once the titles are in (one more request).
    @State private var collections: [CollectionRef] = []
    /// The region's streaming services, for the "Streaming services" row when the text names one.
    @State private var services: [ProviderInfo] = []

    var body: some View {
        NavigationStack {
            content
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies, shows")
                .withRoutes()
        }
    }

    private func matchingServices(_ q: String) -> [ProviderInfo] {
        settings.kidsPolicy == nil ? StreamingProviders.matching(q, in: services) : []
    }

    private var content: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if q.isEmpty {
                    Kicker(text: "Trending this week").padding(.horizontal, 16)
                    PosterGrid(items: trending)
                } else if results.isEmpty && collections.isEmpty && matchingServices(q).isEmpty && !searching {
                    EmptyState(title: "No results", message: "Nothing found for \"\(q)\".", systemImage: "magnifyingglass")
                } else {
                    let matches = matchingServices(q)
                    if !matches.isEmpty { ServiceTiles(services: matches, title: "Streaming services").accessibilityIdentifier("services-row") }
                    if !collections.isEmpty { CollectionsRow(collections: collections) }
                    PosterGrid(items: results)
                }
            }
            .padding(.vertical, 8)
        }
        .background(Theme.bg)
        .navigationTitle("Search")
        .task { trending = (try? await settings.tmdb.trending(nil, week: true)) ?? [] }
        .task(id: query.isEmpty) {
            // The services are asked for once, when the first text is typed.
            if !query.isEmpty, services.isEmpty, settings.kidsPolicy == nil { services = await settings.tmdb.streamingServices() }
        }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { results = []; collections = []; return }
            searching = true
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            results = (try? await settings.tmdb.search(q)) ?? []
            searching = false
            let found = await settings.tmdb.searchCollections(q)
            guard !Task.isCancelled else { return }
            collections = found
        }
    }
}

/// Collections that match the search: poster and name, each opens the collection.
private struct CollectionsRow: View {
    let collections: [CollectionRef]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RowHeader(title: "Collections")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(collections, id: \.id) { c in
                        NavigationLink(value: Route.collection(id: c.id, name: c.name)) {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkBox(url: TMDB.image(c.posterPath ?? c.backdropPath, "w342"), ratio: 2 / 3)
                                    .frame(width: 116)
                                Text(c.name).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                                    .frame(width: 116, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("collection-result-\(c.id)")
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollIndicators(.hidden)
        }
        .accessibilityIdentifier("collections-row")
    }
}

struct MyStuffView: View {
    enum Section: String, CaseIterable { case list = "My List", watched = "Watched", videos = "Videos" }

    @Environment(AppSettings.self) private var settings
    @Environment(Library.self) private var library
    @Environment(PlayerPresenter.self) private var presenter
    @Environment(SyncService.self) private var sync
    @State private var section: Section = .list
    @State private var showSettings = false

    /// My Videos holds links that are not rated, so a kids profile does not get it.
    private var sections: [Section] { settings.kidsPolicy == nil ? Section.allCases : [.list, .watched] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                AccountCard()

                ContinueWatchingRow(cardWidth: 220, idPrefix: "mystuff-continue")

                Picker("Section", selection: $section) {
                    ForEach(sections, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)

                switch section {
                case .list:
                    if library.shownMyList.isEmpty {
                        EmptyState(title: "Your list is empty", message: "Tap My List on any title to save it here.", systemImage: "plus.circle")
                    } else {
                        PosterGrid(items: library.shownMyList.map(\.item))
                    }
                case .watched:
                    if library.watchedItems.isEmpty {
                        EmptyState(title: "Nothing watched yet",
                                   message: "Finished movies appear here automatically, or tap Mark watched on any title.",
                                   systemImage: "checkmark.circle")
                    } else {
                        PosterGrid(items: library.watchedItems)
                    }
                case .videos:
                    if settings.kidsPolicy == nil { VideosSection() }
                }
            }
            .padding(.vertical, 8)
        }
        .background(Theme.bg)
        .navigationTitle("My Stuff")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { sync.guardLeaving("Enter the PIN to open Settings.") { showSettings = true } } label: { Image(systemName: "gearshape") }
                    .accessibilityIdentifier("settings-button")
            }
        }
        .sheet(isPresented: $showSettings) { NavigationStack { SettingsView() } }
    }
}

struct SettingsView: View {
    var reason: String?

    @Environment(AppSettings.self) private var settings
    @Environment(Library.self) private var library
    @Environment(CatalogState.self) private var catalog
    @Environment(\.dismiss) private var dismiss
    @State private var status = ""
    @State private var testing = false
    @State private var confirmClear = false

    var body: some View {
        @Bindable var s = settings
        Form {
            if let reason {
                Section { Text(reason).foregroundStyle(Theme.text2) }
            }
            Section {
                ForEach(Array(settings.servers.enumerated()), id: \.element.id) { index, server in
                    Button {
                        settings.selectServer(server.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(index + 1).  \(server.name)").foregroundStyle(.primary)
                                Text(server.streamBase.isEmpty ? "Not set up" : server.streamBase)
                                    .font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
                            }
                            Spacer()
                            if server.id == settings.activeServerID { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                        }
                    }
                    .accessibilityIdentifier("server-\(server.name)")
                    .swipeActions(edge: .trailing) {
                        if settings.servers.count > 1 {
                            Button("Delete", role: .destructive) { settings.removeServer(server.id) }
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button("Up") { settings.moveServer(server.id, by: -1) }.tint(.blue)
                        Button("Down") { settings.moveServer(server.id, by: 1) }.tint(.indigo)
                    }
                }
                .onMove { settings.moveServers(from: $0, to: $1) }
                Button { settings.addServer() } label: { Label("Add server", systemImage: "plus") }
                    .accessibilityIdentifier("server-add")
            } header: {
                HStack {
                    Text("Media servers")
                    Spacer()
                    EditButton().textCase(nil).accessibilityIdentifier("server-reorder")
                }
            } footer: {
                Text("Tap a server to use it. The order is the priority: tap Edit and drag to change it, or swipe right for Up and Down. If the server in use cannot play a title, the next one down the list is tried for that playback. Swipe left to delete. With a CineFlix account the servers and your choice are shared by all your devices.")
            }

            Section {
                TextField("Name", text: Binding(get: { settings.activeServerName }, set: { settings.renameActiveServer($0) }))
                    .accessibilityIdentifier("server-name")
                TextField("https://stream.example.com", text: $s.streamBase)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Suffix after the title, e.g. ?server=2", text: $s.streamSuffix)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("server-suffix")
                TextField("/movie/{id}", text: $s.moviePath)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("server-movie-path")
                TextField("/tv/{id}/{season}/{episode}", text: $s.tvPath)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("server-tv-path")
                Picker("Returns", selection: $s.streamType) {
                    ForEach(StreamType.allCases) { Text($0.label).tag($0) }
                }
                TextField("Catalog URL (optional)", text: $s.catalogBase)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Access token (optional)", text: $s.serverToken)
            } header: {
                Text("Active server")
            } footer: {
                Text("Plays {url}/movie/{tmdbId}{suffix} and {url}/tv/{tmdbId}/{season}/{episode}{suffix}. The suffix is added exactly as typed. The two path fields are optional: leave them empty for the default, or type your own with {id}, {season} and {episode}, for example /embed/tv/{id}/{season}/{episode}. A path that starts with http:// or https:// is used as the whole address instead of the Stream URL. Choose \"Embed page, shown inside a frame\" for an embed that must run inside an iframe (it answers 404 when opened on its own). The catalog defaults to the Stream URL.")
            }

            Section {
                Toggle("Autoplay next episode", isOn: $s.autoplayNext)
                Toggle("Preview clips", isOn: $s.previews).accessibilityIdentifier("previews-toggle")
                NavigationLink("Preview log") { PreviewLogView() }
            } header: {
                Text("Playback")
            } footer: {
                Text("Near the end of an episode a card offers the next one. With autoplay on it starts after 10 seconds. Preview clips play a short muted piece of the trailer behind a title on Home and on its page (not in Low Power Mode).")
            }

            SyncSettingsSection()

            Section("Catalog (TMDB)") {
                SecureField("TMDB read access token", text: $s.tmdbToken)
                TextField("Language", text: $s.language).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Region (e.g. US)", text: $s.region).textInputAutocapitalization(.characters).autocorrectionDisabled()
            }

            Section {
                SecureField("SubDL API key", text: $s.subdlKey)
                TextField("Languages (e.g. EN,SV)", text: $s.subLangs).textInputAutocapitalization(.characters).autocorrectionDisabled()
            } header: {
                Text("Subtitles (SubDL)")
            } footer: {
                Text("Free key at subdl.com/panel/api. In the player, tap the subtitles button to search.")
            }

            Section {
                Button {
                    Task { await test() }
                } label: {
                    HStack {
                        Text("Test connections")
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(Theme.text2) }
            }

            Section {
                Button("Clear watch history", role: .destructive) { confirmClear = true }
            } footer: {
                Text("Removes Continue Watching and episode progress. My List and Watched are kept.")
            }

            Section {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                    .font(.footnote).foregroundStyle(Theme.dim)
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .confirmationDialog("Clear watch history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { library.clearHistory() }
        }
        .onDisappear {
            Task {
                await ResponseCache.shared.clear()
                await catalog.refresh(settings, force: true)
                await catalog.loadGenres(settings.tmdb)
            }
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        await ResponseCache.shared.clear()
        var lines: [String] = []
        do {
            _ = try await settings.tmdb.genres(.movie)
            lines.append("TMDB: connected")
        } catch {
            lines.append("TMDB: \(error.localizedDescription)")
        }
        if settings.server.isConfigured || !settings.catalogBase.isEmpty {
            if let items = await settings.server.catalog() {
                lines.append("Server: connected (\(items.count) titles)")
            } else {
                lines.append("Server: no /catalog (all titles playable)")
            }
            await catalog.refresh(settings, force: true)
        } else {
            lines.append("Server: not configured")
        }
        status = lines.joined(separator: "\n")
    }
}


/// What the preview player did lately, for finding out why a clip does not play.
private struct PreviewLogView: View {
    var body: some View {
        ScrollView {
            Text(PreviewLog.text)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Preview log")
        .navigationBarTitleDisplayMode(.inline)
    }
}
