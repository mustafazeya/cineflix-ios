import SwiftUI

/// Tiles for streaming services (logo and name). A tap opens Browse for the service, with the Movies / TV toggle keeping it.
struct ServiceTiles: View {
    let services: [ProviderInfo]
    var title: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { RowHeader(title: title) }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(services) { s in
                        NavigationLink(value: Route.provider(id: s.id, name: s.name, type: .movie)) {
                            VStack(spacing: 7) {
                                ArtworkBox(url: TMDB.image(s.logoPath, "w154"), ratio: 1, corner: 14).frame(width: 64)
                                Text(s.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text2)
                                    .lineLimit(2).multilineTextAlignment(.center).frame(width: 76, height: 30, alignment: .top)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(s.name)
                        .accessibilityIdentifier("service-\(s.id)")
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollIndicators(.hidden)
        }
    }
}

/// Browse by streaming service: tiles for the services of the region, then movies and shows of the top services. Subscription, free and
/// ad-supported only (no rent or buy). Kids profiles do not get it.
struct StreamingView: View {
    @Environment(AppSettings.self) private var settings
    @State private var services: [ProviderInfo]?

    /// Services that get their own rows.
    static let rowServices = 6

    var body: some View {
        let region = settings.tmdb.watchRegion
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if let services {
                    if services.isEmpty {
                        EmptyState(title: "No services listed", message: "TMDB has no streaming services for the region \(region).", systemImage: "play.tv")
                    } else {
                        ServiceTiles(services: services)
                        ForEach(services.prefix(Self.rowServices)) { s in
                            DiscoverRow(title: "\(s.name) Movies", type: .movie, params: CatalogParams.popularOn(s.id, region: region))
                            DiscoverRow(title: "\(s.name) Shows", type: .tv, params: CatalogParams.popularOn(s.id, region: region), style: .landscape)
                        }
                    }
                } else {
                    ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 120)
                }
            }
            .padding(.vertical, 8)
            .padding(.bottom, 40)
        }
        .background(Theme.bg)
        .navigationTitle("Streaming")
        .task(id: settings.tmdbToken + settings.region) { services = await settings.tmdb.streamingServices() }
    }
}
