import CoreLocation
import Photos
import SoundWalkCore
import SwiftData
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
    let pixelSize: CGSize
}

enum WalkPhotos {
    /// 1日に出す写真の数
    static let limit = 60
    /// 写真の場所がルートからこれ以上離れていたら、時刻からの場所を使う（写真の場所が古い・ずれている）
    private static let maxOffRoute: CLLocationDistance = 300
    #if DEBUG
    private static let profilesImages = ProcessInfo.processInfo.arguments.contains("--profile-walk-photos")
    #endif

    static var status: PHAuthorizationStatus { PHPhotoLibrary.authorizationStatus(for: .readWrite) }
    static var canRead: Bool { status == .authorized || status == .limited }

    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    /// その日のルートを聴いている間に撮った写真（古い順）
    static func find(in routes: [DayRoute], container: ModelContainer) async -> [WalkPhoto] {
        guard canRead, !routes.isEmpty else { return [] }
        let worker = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled,
                  let start = routes.lazy.map(\.timeRange.lowerBound).min(),
                  let end = routes.lazy.map(\.timeRange.upperBound).max() else { return [WalkPhoto]() }
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@", start as NSDate, end as NSDate)
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            let assets = PHAsset.fetchAssets(with: .image, options: options)
            var photos: [WalkPhoto] = []
            var lastRouteID: UUID?
            var points: [TimedCoordinate] = []
            assets.enumerateObjects { asset, _, stop in
                if Task.isCancelled { stop.pointee = true; return }
                guard let takenAt = asset.creationDate,
                      let route = routes.first(where: { $0.timeRange.contains(takenAt) }) else { return }
                if lastRouteID != route.id {
                    points = autoreleasepool {
                        (try? DayRecordSnapshot.routePoints(for: route.id, in: ModelContext(container))) ?? []
                    }
                    lastRouteID = route.id
                }
                guard let onRoute = PlayRoute.interpolate(points, at: takenAt) else { return }
                var coordinate = onRoute
                if let location = asset.location,
                   location.distance(from: CLLocation(latitude: onRoute.latitude, longitude: onRoute.longitude)) <= maxOffRoute {
                    coordinate = GeoPoint(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
                }
                photos.append(WalkPhoto(id: asset.localIdentifier, takenAt: takenAt, coordinate: coordinate,
                                        playID: route.id, colorIndex: route.colorIndex,
                                        pixelSize: CGSize(width: asset.pixelWidth, height: asset.pixelHeight)))
                if photos.count >= limit { stop.pointee = true }
            }
            return photos
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    /// 表示または書き出しに必要なピクセルサイズの写真を読む。
    static func image(id: String, targetSize: CGSize, contentMode: PHImageContentMode) async -> UIImage? {
        guard !Task.isCancelled, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let manager = PHImageManager.default()
        return await WalkPhotoRequest.load { result in
            #if DEBUG
            if profilesImages {
                let detail = "width=\(Int(targetSize.width)) height=\(Int(targetSize.height)) mode=\(contentMode.rawValue)"
                Task { @MainActor in AppEventLog.record("walkPhotoRequest", detail) }
            }
            #endif
            return manager.requestImage(for: asset, targetSize: targetSize, contentMode: contentMode,
                                        options: options, resultHandler: result)
        } cancelling: { id in
            manager.cancelImageRequest(id)
        }
    }
}

/// 写真1枚（一覧の小さい画像・大きく見る画面）
struct WalkPhotoImage: View {
    let photo: WalkPhoto
    var fill = true
    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (request: Request, image: UIImage)?

    private struct Request: Equatable {
        let id: String
        let targetSize: CGSize
        let fill: Bool
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let request = Request(id: photo.id, targetSize: targetSize(for: size), fill: fill)
            ZStack {
                if let loaded, loaded.request.id == photo.id {
                    Image(uiImage: loaded.image).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
                        .accessibilityIdentifier(fill ? "records.photo.thumbnail" : "records.photo.detailImage")
                } else {
                    Color.secondary.opacity(0.15)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .task(id: request) {
                let size = request.targetSize
                guard loaded?.request != request,
                      size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
                let image = await WalkPhotos.image(id: request.id, targetSize: size, contentMode: request.fill ? .aspectFill : .aspectFit)
                guard !Task.isCancelled, let image else { return }
                loaded = (request, image)
            }
        }
    }

    private func targetSize(for viewport: CGSize) -> CGSize {
        let pixels = CGSize(width: (viewport.width * displayScale).rounded(.up), height: (viewport.height * displayScale).rounded(.up))
        let source = photo.pixelSize
        guard !fill, source.width > 0, source.height > 0 else { return pixels }
        // ツールバーなどで枠だけが変わっても、写真自体の表示サイズが同じなら再取得しない。
        let scale = min(1, pixels.width / source.width, pixels.height / source.height)
        return CGSize(width: min(pixels.width, (source.width * scale).rounded(.up)),
                      height: min(pixels.height, (source.height * scale).rounded(.up)))
    }
}

/// 写真を大きく見る（下に、撮ったときに聴いていた曲）
struct WalkPhotoDetail: View {
    let photo: WalkPhoto
    let play: DayRecordPlay?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var shareItem: PhotoShareItem?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                WalkPhotoImage(photo: photo, fill: false)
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
                        if let shareItem { PhotoShareView.present(shareItem) }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("曲と一緒に共有")
                    .disabled(shareItem == nil)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
            .task(id: photo.id) { await prepareShareItem() }
        }
    }

    private func prepareShareItem() async {
        let songPositionMs: Int?
        if let play {
            let container = context.container
            let id = play.playID
            let takenAt = photo.takenAt
            let worker = Task.detached(priority: .userInitiated) { () -> Int? in
                guard !Task.isCancelled else { return nil }
                var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.playID == id })
                descriptor.fetchLimit = 1
                descriptor.propertiesToFetch = [\.runsData]
                let context = ModelContext(container)
                guard let record = try? context.fetch(descriptor).first else { return nil }
                return ShareVideoTiming.songPosition(at: takenAt, runs: record.runs)
            }
            songPositionMs = await withTaskCancellationHandler(operation: { await worker.value },
                                                               onCancel: { worker.cancel() })
        } else {
            songPositionMs = nil
        }
        guard !Task.isCancelled else { return }
        let song: MusicShareItem? = play.map {
            .song(id: $0.trackID, title: $0.title, artist: $0.artist, album: $0.album, artworkURL: $0.artworkURL)
        }
        shareItem = PhotoShareItem(photoID: photo.id, takenAt: photo.takenAt, song: song,
                                   songPositionMs: songPositionMs, songDurationMs: play?.durationMs)
    }
}
