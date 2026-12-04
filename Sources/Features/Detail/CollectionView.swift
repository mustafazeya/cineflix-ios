import SwiftUI

/// A TMDB collection (a franchise): hero, a Play/Resume button for the next movie not yet watched, and its movies in release order.
struct CollectionView: View {
    let id: Int
    let name: String

    @Environment(AppSettings.self) private var settings
    @Environment(Library.self) private var library
    @Environment(CatalogState.self) private var catalog
    @Environment(PlayerPresenter.self) private var presenter

    @State private var info: CollectionInfo?
    @State private var error: String?
    @State private var blocked = false
    @State private var expanded = false

    private struct LoadKey: Hashable { let id: Int; let policy: KidsPolicy? }

    var body: some View {
        ScrollView {
            if let info {
                content(info)
            } else if blocked {
                if settings.kidsPolicy == nil {
                    EmptyState(title: "This title is not available.", message: "", systemImage: "hand.raised")
                } else {
                    EmptyState(title: "Not available on this profile", message: "This collection is outside the age limit set for this profile.", systemImage: "hand.raised")
                }
            } else if let error {
                EmptyState(title: "Couldn't load this collection", message: error, systemImage: "exclamationmark.triangle")
            } else {
                ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 260)
            }
        }
        .background(Theme.bg)
        .ignoresSafeArea(edges: .top)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: LoadKey(id: id, policy: settings.kidsPolicy)) { await load() }
        .task { await catalog.refresh(settings) }
    }

    // MARK: Layout

    @ViewBuilder
    private func content(_ c: CollectionInfo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            hero(c)

            VStack(alignment: .leading, spacing: 14) {
                Kicker(text: "Collection")
                Text(c.name).font(.cfLargeTitle).tracking(-0.8).frame(maxWidth: .infinity, alignment: .leading)
                Text([c.countText, c.yearSpan].compactMap { $0 }.joined(separator: " \u{00B7} "))
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text2)
                    .accessibilityIdentifier("collection-meta")
                playButton(c)
                if !c.overview.isEmpty {
                    Text(c.overview)
                        .font(.system(size: 15)).foregroundStyle(Theme.text2).lineSpacing(3)
                        .lineLimit(expanded ? nil : 4)
                        .onTapGesture { withAnimation(.easeOut) { expanded.toggle() } }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, -70)

            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(c.parts, id: \.ref) { part in
                    CollectionPartRow(item: part)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 28)
            .padding(.bottom, 40)
        }
    }

    private func hero(_ c: CollectionInfo) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 300)
            .overlay(Artwork(url: TMDB.image(c.backdropPath ?? c.parts.compactMap(\.backdropPath).first ?? c.posterPath, "w1280")))
            .clipped()
            .overlay {
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.5), location: 0),
                    .init(color: .clear, location: 0.3),
                    .init(color: Theme.bg.opacity(0.7), location: 0.75),
                    .init(color: Theme.bg, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
    }

    /// The movie the button plays: the first one not watched yet, or the first when all are watched.
    private func target(_ c: CollectionInfo) -> MediaItem? {
        CollectionOrder.next(c.parts, today: TMDB.today, date: \.date, watched: { library.isWatched($0.ref) })
    }

    @ViewBuilder
    private func playButton(_ c: CollectionInfo) -> some View {
        if let item = target(c) {
            let available = catalog.has(item.ref)
            let progress = library.resumable(item.ref)
            VStack(alignment: .leading, spacing: 6) {
                Button { play(item, progress: progress) } label: {
                    Label(label(progress: progress, available: available), systemImage: available == false ? "nosign" : "play.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(available == false)
                .opacity(available == false ? 0.5 : 1)
                .accessibilityIdentifier("collection-play")
                Text(item.title + (item.year.map { " (\($0))" } ?? ""))
                    .font(.system(size: 13)).foregroundStyle(Theme.dim).lineLimit(1)
            }
        }
    }

    private func label(progress: WatchProgress?, available: Bool?) -> String {
        if available == false { return "Not in your library" }
        if !settings.server.isConfigured { return "Set up streaming" }
        if let p = progress, !p.finished, p.position > 30 { return "Resume" }
        return "Play"
    }

    private func play(_ item: MediaItem, progress: WatchProgress?) {
        if let p = progress, !p.finished {
            presenter.resume(p, settings: settings)
        } else {
            presenter.play(PlaybackRequest(ref: item.ref, title: item.title, subtitle: item.year, backdropPath: item.backdropPath,
                                           posterPath: item.posterPath, item: item), settings: settings)
        }
    }

    // MARK: Data

    private func load() async {
        blocked = false
        error = nil
        do {
            let c = try await settings.tmdb.collection(id)
            withAnimation(.easeOut(duration: 0.3)) { info = c }
        } catch TMDB.Failure.blocked {
            info = nil
            blocked = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// One movie of a collection: poster, title, year and rating, a short overview and a check when it is watched. Opens its page.
private struct CollectionPartRow: View {
    let item: MediaItem
    @Environment(Library.self) private var library

    var body: some View {
        let watched = library.isWatched(item.ref)
        NavigationLink(value: Route.title(item.ref)) {
            HStack(alignment: .top, spacing: 12) {
                ArtworkBox(url: TMDB.image(item.posterPath ?? item.backdropPath, "w185"), ratio: 2 / 3)
                    .frame(width: 84)
                    .overlay(alignment: .topTrailing) { if watched { WatchedBadge().padding(4) } }
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                    MetaLine(rating: item.rating, parts: [item.year].compactMap { $0 })
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    if !item.overview.isEmpty {
                        Text(item.overview).font(.system(size: 13)).foregroundStyle(Theme.dim).lineLimit(3)
                    }
                }
                Spacer(minLength: 0)
            }
            .opacity(watched ? 0.6 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("collection-part-\(item.id)")
        .accessibilityValue(watched ? "Watched" : "")
    }
}
