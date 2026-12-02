import MusicKit
import SwiftUI

/// 公開のMusicKitで読める、アーティストの追加の並び。基本の曲・作品とは別に読み、失敗しても基本のページは残す。
struct ArtistExtras: Sendable {
    var live: [AlbumSummary] = []
    var compilations: [AlbumSummary] = []
    var appearsOn: [AlbumSummary] = []
    var featured: [AlbumSummary] = []
    var videos: [MusicVideo] = []
    var playlists: [Playlist] = []
    var similar: [Artist] = []

    var itemCount: Int {
        live.count + compilations.count + appearsOn.count + featured.count + videos.count + playlists.count + similar.count
    }

    static func load(id: String) async throws -> Self {
        var request = MusicCatalogResourceRequest<Artist>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.liveAlbums, .compilationAlbums, .appearsOnAlbums, .featuredAlbums,
                              .featuredPlaylists, .similarArtists, .topMusicVideos]
        guard let artist = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
        return Self(live: albums(artist.liveAlbums), compilations: albums(artist.compilationAlbums),
                    appearsOn: albums(artist.appearsOnAlbums), featured: albums(artist.featuredAlbums),
                    // ミュージックビデオは新しい順（日付のないものは最後）
                    videos: (artist.topMusicVideos ?? []).sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) },
                    playlists: Array(artist.featuredPlaylists ?? []),
                    similar: Array(artist.similarArtists ?? []))
    }

    private static func albums(_ items: MusicItemCollection<Album>?) -> [AlbumSummary] {
        (items ?? []).map {
            AlbumSummary(id: $0.id.rawValue, name: $0.title,
                         kind: $0.isSingle == true ? .single : $0.isCompilation == true ? .compilation : .album,
                         releaseDate: $0.releaseDate.map { $0.formatted(.iso8601.year().month().day().dateSeparator(.dash)) },
                         artworkURL: $0.artwork?.url(width: 600, height: 600), totalTracks: $0.trackCount,
                         isExplicit: $0.contentRating == .explicit, artistName: $0.artistName)
        }
    }
}

/// 映像はApple Musicで開き、プレイリストとアーティストはアプリ内のページへ移る。
struct ArtistExtraShelves: View {
    enum Part { case videos, discovery }
    let extras: ArtistExtras
    var part: Part = .discovery
    let onOpen: (MusicDestination) -> Void
    /// 「同じタイプのアーティスト」の見出しの「›」（一覧のページはアーティストのページが出す）
    var onShowAllArtists: () -> Void = {}
    @Environment(\.openURL) private var openURL
    @State private var showsAllVideos = false

    var body: some View {
        switch part {
        case .videos:
            if !extras.videos.isEmpty { videos }
        case .discovery:
            VStack(alignment: .leading, spacing: 30) {
                if !extras.playlists.isEmpty { moreToHear }
                if !extras.similar.isEmpty { similarArtists }
            }
        }
    }

    private var videos: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { showsAllVideos = true } label: {
                heading("ミュージックビデオ", more: true)
            }.buttonStyle(.plain)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(extras.videos) { video in videoCard(video) }
                }.padding(.horizontal, 20)
            }.scrollIndicators(.hidden)
        }
        .sheet(isPresented: $showsAllVideos) {
            NavigationStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(extras.videos) { video in videoCard(video) }
                    }.padding(20)
                }
                .navigationTitle("ミュージックビデオ")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { showsAllVideos = false } } }
            }.preferredColorScheme(.dark)
        }
    }

    private func videoCard(_ video: MusicVideo) -> some View {
        Button {
            if let url = video.url { openURL(url) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                // 元の縦横比を保って横長に描く。正方形の画像を中央で切り抜かない
                if let artwork = video.artwork {
                    ArtworkImage(artwork, width: 312, height: 176)
                        .scaledToFill().frame(width: 312, height: 176).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08))
                        .frame(width: 312, height: 176)
                        .overlay { Image(systemName: "play.rectangle").font(.title) }
                }
                Text(video.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let date = video.releaseDate {
                    Text(date.formatted(.dateTime.year().locale(Locale(identifier: "ja_JP"))))
                        .font(.footnote).foregroundStyle(.white.opacity(0.6))
                }
            }.frame(width: 312, alignment: .leading)
        }.buttonStyle(.plain).disabled(video.url == nil)
            .accessibilityHint("Apple Musicでビデオを開く")
    }

    /// 公開APIで返る関連プレイリストを、画像・名前・操作の縦のリストで出す
    private var moreToHear: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("さらに聴こう").padding(.bottom, 12)
            ForEach(Array(extras.playlists.enumerated()), id: \.element.id) { index, playlist in
                HStack(spacing: 12) {
                    MusicZoomButton(key: "related-playlist-\(playlist.id)") {
                        onOpen(MusicDestination(route: .playlist(playlist.id.rawValue), artworkSourceID: $0))
                    } label: {
                        HStack(spacing: 12) {
                            MusicArtwork(artwork: playlist.artwork, size: 92, cornerRadius: 6)
                            Text(playlist.name).font(.subheadline.weight(.semibold))
                                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Menu {
                        Button("プレイリストを開く", systemImage: "music.note.list") {
                            onOpen(MusicDestination(route: .playlist(playlist.id.rawValue)))
                        }
                        if let url = playlist.url {
                            ShareLink(item: url) { Label("共有", systemImage: "square.and.arrow.up") }
                            Button("Apple Musicで開く", systemImage: "arrow.up.right") { openURL(url) }
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.body.weight(.bold))
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel("その他の操作")
                }.padding(.horizontal, 20).padding(.vertical, 8)
                if index < extras.playlists.count - 1 {
                    Divider().overlay(.white.opacity(0.1)).padding(.leading, 124).padding(.trailing, 20)
                }
            }
        }
    }

    private var similarArtists: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: onShowAllArtists) {
                heading("同じタイプのアーティスト", more: true)
            }.buttonStyle(.plain)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(extras.similar) { artist in
                        MusicZoomButton(key: "similar-artist-\(artist.id)") {
                            let route = MusicRoute.artist(ArtistRef(id: artist.id.rawValue, name: artist.name))
                            onOpen(MusicDestination(route: route, artworkSourceID: $0))
                        } label: {
                            VStack(spacing: 6) {
                                MusicArtwork(artwork: artist.artwork, size: 96).clipShape(Circle())
                                Text(artist.name).font(.footnote.weight(.semibold))
                                    .lineLimit(2).multilineTextAlignment(.center)
                            }.frame(width: 96)
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 20)
            }.scrollIndicators(.hidden)
        }
    }

    private func heading(_ title: String, more: Bool = false) -> some View {
        HStack(spacing: 5) {
            Text(title).font(.title3.bold())
            if more { Image(systemName: "chevron.right").font(.headline).foregroundStyle(.white.opacity(0.6)) }
        }.padding(.horizontal, 20)
    }
}
