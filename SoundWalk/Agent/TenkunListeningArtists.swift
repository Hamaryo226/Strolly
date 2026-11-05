import SwiftUI

struct TenkunListeningArtists: View {
    let names: [String]
    let onOpen: (ArtistRef) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(names, id: \.self) { name in
                    ArtistTile(name: name, onOpen: onOpen)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private struct ArtistTile: View {
        let name: String
        let onOpen: (ArtistRef) -> Void
        @State private var link: TenkunCatalog.ArtistLink?
        @ScaledMetric(relativeTo: .subheadline) private var tileWidth = 94.0

        var body: some View {
            Group {
                if let link {
                    Button {
                        onOpen(link.artist)
                    } label: {
                        tile(artwork: link.artworkURL)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("アーティストページを開く")
                } else {
                    tile(artwork: nil)
                }
            }
            .task(id: name) {
                guard link == nil else { return }
                let result = await TenkunCatalog.artistLink(named: name)
                if !Task.isCancelled { link = result }
            }
        }

        private func tile(artwork: URL?) -> some View {
            VStack(spacing: 7) {
                Group {
                    if let artwork {
                        Artwork(url: artwork, size: 52, cornerRadius: 26)
                    } else {
                        Image(systemName: "person.fill")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 52, height: 52)
                            .background(Color(uiColor: .tertiarySystemFill), in: .circle)
                    }
                }
                .accessibilityHidden(true)
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 10)
            .frame(width: tileWidth)
            .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 16))
            .contentShape(.rect)
        }
    }
}
