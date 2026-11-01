import CoreLocation
import Photos
import SoundWalkCore
import SwiftUI

/// 散歩中に撮った写真（記録の日の画面）。曲を聴いている間に撮った写真を、その曲と結び、ルートの上に置く。
/// - 写真の場所が分かればそこ。分からない・ルートから遠い（300m 超）ときは、撮った時刻にルートのどこにいたか
/// - 写真の読み込みの許可は、画面のボタンを押したときに聞く（何もしないうちには聞かない）
struct WalkPhoto: Identifiable, Sendable {
    let id: String
    let takenAt: Date
    let coordinate: GeoPoint
    let playID: UUID
    let colorIndex: Int
}

enum WalkPhotos {
    /// 1日に出す写真の数
    static let limit = 60
    /// 写真の場所がルートからこれ以上離れていたら、時刻からの場所を使う（写真の場所が古い・ずれている）
    private static let maxOffRoute: CLLocationDistance = 300

    static var status: PHAuthorizationStatus { PHPhotoLibrary.authorizationStatus(for: .readWrite) }
    static var canRead: Bool { status == .authorized || status == .limited }

    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// その日のルートを聴いている間に撮った写真（古い順）
    static func find(in routes: [DayRoute]) async -> [WalkPhoto] {
        guard canRead else { return [] }
        let spans = routes.compactMap { route -> (route: DayRoute, start: Date, end: Date)? in
            guard let first = route.points.first?.timestamp, let last = route.points.last?.timestamp else { return nil }
            return (route, first, last)
        }
        guard let start = spans.map(\.start).min(), let end = spans.map(\.end).max() else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@", start as NSDate, end as NSDate)
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            let assets = PHAsset.fetchAssets(with: .image, options: options)
            var photos: [WalkPhoto] = []
            assets.enumerateObjects { asset, _, stop in
                guard let takenAt = asset.creationDate,
                      let span = spans.first(where: { $0.start <= takenAt && takenAt <= $0.end }),
                      let onRoute = PlayRoute.interpolate(span.route.points, at: takenAt) else { return }
                var coordinate = onRoute
                if let location = asset.location,
                   location.distance(from: CLLocation(latitude: onRoute.latitude, longitude: onRoute.longitude)) <= maxOffRoute {
                    coordinate = GeoPoint(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
                }
                photos.append(WalkPhoto(id: asset.localIdentifier, takenAt: takenAt, coordinate: coordinate,
                                        playID: span.route.id, colorIndex: span.route.colorIndex))
                if photos.count >= limit { stop.pointee = true }
            }
            return photos
        }.value
    }

    /// 写真の画像（大きさは points × 画面の倍率）
    static func image(id: String, side: CGFloat) async -> UIImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let pixels = side * 3
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels),
                                                  contentMode: .aspectFill, options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }
}

/// 写真1枚（一覧の小さい画像・大きく見る画面）
struct WalkPhotoImage: View {
    let id: String
    let side: CGFloat
    var fill = true
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                if fill {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(uiImage: image).resizable().scaledToFit()
                }
            } else {
                Color.secondary.opacity(0.15)
            }
        }
        .task(id: id) { image = await WalkPhotos.image(id: id, side: side) }
    }
}

/// 写真を大きく見る（下に、撮ったときに聴いていた曲）
struct WalkPhotoDetail: View {
    let photo: WalkPhoto
    let play: TrackPlayRecord?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                WalkPhotoImage(id: photo.id, side: 600, fill: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let play {
                    HStack(spacing: 12) {
                        Artwork(url: play.artworkURL, size: 48, cornerRadius: 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("このとき聴いていた曲").font(.caption).foregroundStyle(.secondary)
                            Text(play.title).font(.headline).lineLimit(1)
                            Text(play.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 16)
            .navigationTitle(photo.takenAt.formatted(.dateTime.hour().minute()))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 写真の下に、このとき聴いていた曲を載せた1枚の画像にして送る（確かめる画面を出してから）
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        PhotoShareView.present(PhotoShareItem(photo: photo, play: play))
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("曲と一緒に共有")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }
}
