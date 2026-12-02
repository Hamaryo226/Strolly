#if DEBUG
import MapKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// 共有の画像の見た目を確かめる（`--share-card-demo`）。見本の曲と散歩の画像を、形・色ごとに
/// Documents/ShareCards に PNG で書き出し、散歩の共有の画面を出す（`--share-card-demo-song` なら楽曲の共有の画面）
enum ShareCardDemo {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("--share-card-demo") }

    private static let artwork = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/cf/59/3d/cf593d2f-5811-9fdd-e5cd-adca9ed2575a/PCCA_06312_A.jpg/600x600bb.jpg")

    static let song = MusicShareItem.song(id: "1752992582", title: "LAZY", artist: "a子", album: "GENE", artworkURL: artwork)
    /// 長い日本語の曲名・ジャケットなし
    static let longSong = MusicShareItem.song(id: "1", title: "夜明け前の交差点で、きみが口ずさんだ知らない歌のこと（アコースティック・バージョン）",
                                              artist: "とても長い名前のアーティストと仲間たち feat. だれか", album: "まだ名前のないアルバム",
                                              artworkURL: nil)

    /// 代々木公園のあたりを歩いた見本（5曲）
    static var walk: WalkShareData {
        let titles = [("LAZY", "a子", artwork), ("夜明け前の交差点で、きみが口ずさんだ歌", "見本のアーティスト", nil),
                      ("Blue Hour", "Sample Band", nil), ("散歩道", "見本", artwork), ("帰り道のうた", "デモ", nil)]
        var lat = 35.6650, lon = 139.6950
        let songs = titles.enumerated().map { index, item -> WalkShareData.Song in
            var line: [GeoPoint] = []
            for step in 0..<30 {
                let angle = Double(index) * 1.25 + Double(step) * 0.05
                lat += cos(angle) * 0.00022
                lon += sin(angle) * 0.00026 + sin(Double(step) * 0.6) * 0.00004
                line.append(GeoPoint(latitude: lat, longitude: lon))
            }
            // 3曲目はジャケットの URL を持たない記録（カタログから読み直せるか確かめる）
            return WalkShareData.Song(title: item.0, artist: item.1, artworkURL: item.2, colorIndex: index,
                                      trackID: index == 2 ? "1752992582" : nil, lines: [line])
        }
        let day = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 27)) ?? Date()
        return WalkShareData(day: day, songs: songs, distanceMeters: 3420, timeSpan: "14:02〜14:31")
    }

    /// 見本の散歩の曲を、記録と同じ形（`TrackPlayRecord`）でメモリだけの入れ物に入れて、週の振り返りを作る
    @MainActor
    private static func demoRecap(_ walk: WalkShareData) -> (WeeklyRecap, [[GeoPoint]])? {
        guard let container = try? ModelContainer(for: Schema(PersistenceSchema.models),
                                                  configurations: ModelConfiguration(isStoredInMemoryOnly: true)) else { return nil }
        let context = container.mainContext
        let start = RecapPeriod.week.start(of: Date())
        for (index, song) in walk.songs.enumerated() {
            // 上の曲ほど多く聴いた（LAZY は5回）
            for time in 0..<(5 - index) {
                let at = start.addingTimeInterval(Double(time) * 86_400 + Double(index) * 600 + 3600 * 10)
                let points = (song.lines.first ?? []).enumerated().map { i, p in
                    ["timestamp": at.timeIntervalSinceReferenceDate + Double(i) * 6,
                     "coordinate": ["latitude": p.latitude, "longitude": p.longitude]] as [String: Any]
                }
                let json: [String: Any] = ["segments": [["songStartMs": 0, "songEndMs": 180_000, "points": points]],
                                           "hasApproximateEdges": false]
                let record = TrackPlayRecord(playID: UUID(),
                                             track: TrackInfo(id: "demo-recap-\(index)", title: song.title, artist: song.artist,
                                                              durationMs: 180_000, artworkURL: song.artworkURL),
                                             observedAt: at)
                record.status = .processed
                if let data = try? JSONSerialization.data(withJSONObject: json),
                   let route = try? JSONDecoder().decode(PlayRoute.self, from: data) {
                    record.route = route
                }
                context.insert(record)
            }
        }
        try? context.save()
        guard let (recap, routes) = try? WeeklyRecap.load(period: .week, start: start, context: context),
              let lines = try? routes.load(in: context) else { return nil }
        return (recap, lines)
    }

    /// bright なら明るい写真の代わり（昼の色の地図を斜めから）
    private static func demoPhoto(bright: Bool = false) async -> UIImage? {
        let options = MKMapSnapshotter.Options()
        options.camera = MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: 35.6595, longitude: 139.7005),
                                     fromDistance: 700, pitch: 62, heading: 200)
        options.mapType = bright ? .standard : .satelliteFlyover
        options.traitCollection = UITraitCollection(userInterfaceStyle: .light)
        options.size = CGSize(width: 640, height: 1138)
        options.scale = 3
        return try? await MKMapSnapshotter(options: options).start().image
    }

    @MainActor
    static func run() async {
        guard isEnabled else { return }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShareCards", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func save(_ image: UIImage?, _ name: String) {
            guard let data = image?.pngData() else { return }
            try? data.write(to: folder.appendingPathComponent("\(name).png"))
        }

        let cover = await ArtworkCache.shared.image(artwork!, pixels: 1200)
        for (name, item, image) in [("song", song, cover), ("song-long", longSong, nil)] {
            let tint = ShareTint.color(of: image, fallbackKey: item.title)
            for format in ShareCardFormat.allCases {
                for style in ShareCardStyle.allCases {
                    save(ShareCardRenderer.image(MusicShareCard(item: item, artwork: image, tint: tint, style: style, format: format),
                                                 format: format), "\(name)-\(format)-\(style)")
                }
            }
        }

        let walk = walk
        var artworks: [URL: UIImage] = [:]
        for url in walk.artworkURLs { artworks[url] = await ArtworkCache.shared.image(url, pixels: 800) }
        let tint = ShareTint.color(of: cover, fallbackKey: walk.title)
        for format in ShareCardFormat.allCases {
            for style in ShareCardStyle.allCases {
                let map = await WalkShareMap.render(walk, size: WalkShareCard.mapSize(format), dark: style.isDark,
                                                    maxPins: WalkShareCard.maxPins(format), avoid: WalkShareCard.pinAvoid(format))
                save(ShareCardRenderer.image(WalkShareCard(data: walk, map: map, artworks: artworks, tint: tint, style: style, format: format),
                                             format: format), "walk-\(format)-\(style)")
            }
        }
        // 週の振り返り（見本の散歩の曲を、何日かに分けて何回か聴いたもの）
        if let (recap, lines) = demoRecap(walk) {
            var data = RecapShareData(recap: recap, lines: lines)
            // 見本の曲はカタログの曲ではないので、ジャンルは見本のものを入れる
            data.genres = ["J-Pop", "オルタナティブ", "ロック"]
            for format in ShareCardFormat.allCases {
                for style in ShareCardStyle.allCases {
                    let map = await RecapShareMap.render(lines: data.lines, size: RecapShareCard.mapSize(format), dark: style.isDark)
                    save(ShareCardRenderer.image(RecapShareCard(data: data, map: map, artworks: artworks, tint: tint, style: style, format: format),
                                                 format: format), "recap-\(format)-\(style)")
                }
            }
        }
        // 散歩中の写真（写真ライブラリは使わず、渋谷の交差点を斜めから見た航空写真を見本の写真にする）
        let photo = await demoPhoto()
        let brightPhoto = await demoPhoto(bright: true)
        let photoItem = PhotoShareItem(photoID: "demo", takenAt: Date(), song: song)
        let longPhotoItem = PhotoShareItem(photoID: "demo", takenAt: Date(), song: longSong)
        for format in ShareCardFormat.allCases {
            save(ShareCardRenderer.image(PhotoShareCard(item: photoItem, photo: photo, artwork: cover, tint: tint, format: format),
                                         format: format), "photo-\(format)")
            save(ShareCardRenderer.image(PhotoShareCard(item: longPhotoItem, photo: photo, artwork: nil,
                                                        tint: ShareTint.color(of: nil, fallbackKey: longSong.title), format: format),
                                         format: format), "photo-long-\(format)")
            save(ShareCardRenderer.image(PhotoShareCard(item: photoItem, photo: brightPhoto, artwork: cover, tint: tint, format: format),
                                         format: format), "photo-bright-\(format)")
        }
        print("ShareCardDemo: \(folder.path)")

        try? await Task.sleep(for: .seconds(1))
        if ProcessInfo.processInfo.arguments.contains("--share-card-demo-photo") {
            PhotoShareView.present(photoItem, photo: photo)
        } else if ProcessInfo.processInfo.arguments.contains("--share-card-demo-song") {
            MusicShareView.present(song)
        } else {
            WalkShareView.present(walk)
        }
    }
}
#endif
