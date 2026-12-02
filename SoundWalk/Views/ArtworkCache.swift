import ImageIO
import UIKit
import UniformTypeIdentifiers

/// ジャケットの画像を、出す大きさに縮めて覚えておく（メモリと端末のキャッシュ）。
///
/// - Apple Music のジャケットの URL（…/600x600bb.jpg）は、出す大きさに合わせた小さい画像の URL に書き換えて読む
///   （地図の吹き出しは 40pt なので 600px は大きすぎる。読む量も、画像を開く手間も減る）
/// - 読んだ画像は、出す大きさに縮めて開いた形でメモリに置く。同じ画像をもう一度出すとき（地図を動かして吹き出しを
///   まとめ直したとき・画面を行き来したとき）は、読み直さず、開き直しもせず、その場で出す
/// - 縮めた画像は端末のキャッシュにも残し、次に起動したときも通信せずに出す
/// - 同じ画像を同時にいくつもの所から頼んでも、読むのは1回
final class ArtworkCache: @unchecked Sendable {
    static let shared = ArtworkCache()

    /// 画像は持たず、描画中に繰り返し使う URL とキャッシュキーだけを覚える。
    private final class Request {
        let url: URL
        let key: NSString

        init(url: URL, key: NSString) {
            self.url = url
            self.key = key
        }
    }

    private static let requests: NSCache<NSString, Request> = {
        let cache = NSCache<NSString, Request>()
        cache.countLimit = 1024
        return cache
    }()

    private let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private let lock = NSLock()
    private typealias Subscriber = CheckedContinuation<UIImage?, Never>
    private typealias SourceWaiter = CheckedContinuation<Data?, Never>

    // キューの状態と購読者は、ArtworkCache の lock の中でだけ変更する。
    private final class Load: @unchecked Sendable {
        let url: URL
        let pixels: Int
        let key: String
        var subscribers: [UUID: Subscriber] = [:]
        var hasStarted = false
        var downloadID: UUID?
        var isLarge: Bool { pixels >= 1_200 }
        var waitingOrder: UInt64 = 0
        weak var previousWaitingLoad: Load?
        var nextWaitingLoad: Load?

        init(url: URL, pixels: Int, key: String) {
            self.url = url
            self.pixels = pixels
            self.key = key
        }
    }

    /// 大きい画像の枠が満杯でも、後続の小さい画像を待機列の先頭から取り出せるようにする。
    private struct WaitingLoads {
        private struct List {
            var first: Load?
            private var last: Load?

            mutating func append(_ load: Load) {
                load.previousWaitingLoad = last
                if let last { last.nextWaitingLoad = load }
                else { first = load }
                last = load
            }

            mutating func remove(_ load: Load) {
                let previous = load.previousWaitingLoad
                let next = load.nextWaitingLoad
                if let previous { previous.nextWaitingLoad = next }
                else { first = next }
                if let next { next.previousWaitingLoad = previous }
                else { last = previous }
                load.previousWaitingLoad = nil
                load.nextWaitingLoad = nil
            }
        }

        private var thumbnails = List()
        private var largeImages = List()
        private var nextOrder: UInt64 = 0

        var isEmpty: Bool { thumbnails.first == nil && largeImages.first == nil }
        var hasThumbnail: Bool { thumbnails.first != nil }

        mutating func append(_ load: Load) {
            load.waitingOrder = nextOrder
            nextOrder &+= 1
            if load.isLarge { largeImages.append(load) }
            else { thumbnails.append(load) }
        }

        mutating func remove(_ load: Load) {
            if load.isLarge { largeImages.remove(load) }
            else { thumbnails.remove(load) }
        }

        func first(allowingLarge: Bool) -> Load? {
            let thumbnail = thumbnails.first
            guard allowingLarge, let large = largeImages.first else { return thumbnail }
            if let thumbnail, thumbnail.waitingOrder < large.waitingOrder { return thumbnail }
            return large
        }
    }

    private struct Download {
        let id: UUID
        let task: Task<Void, Never>
        var keys: Set<String>
        var waiters: [String: SourceWaiter]
        var data: Data?
        var hasDecodedImage = false
        var idleCancellation: Task<Void, Never>?
    }

    private struct LoadedArtwork {
        let image: UIImage
        var diskFile: URL?
        var encodedSource: Data?

        var retainedBytes: Int {
            let bitmapBytes = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            return bitmapBytes + (encodedSource?.count ?? 0)
        }
    }

    private let maxConcurrentLoads: Int
    private var activeLoads = 0
    private var cancellingLoads = 0
    // 大きなビットマップは読み込み開始から縮小画像の保存まで、専用の枠を使う。
    private static let largeLoadLimit = 2
    private var largeLoads = 0
    // 書き込み中にメモリキャッシュから追い出されても、同じファイルの生成を重ねない。
    private var writingImages: [String: UIImage] = [:]
    private var pendingWriteBytes = 0
    private static let writeOverlap = 2
    private static let writeOverlapByteLimit = 16 * 1024 * 1024
    private var waitingLoads = WaitingLoads()
    private var inFlight: [String: Load] = [:]
    private var loadsByURL: [URL: Int] = [:]
    private var downloads: [URL: Download] = [:]
    // スクロールですぐに戻る間は同じ通信を使い、その後は画面外の通信を止める。
    private static let unusedDownloadGrace: Duration = .milliseconds(300)
    /// 待機中の別サイズへ引き継ぐ、まだ縮小していない画像データの上限。
    private static let handoffByteLimit = 8 * 1024 * 1024
    private var handoffBytes = 0
    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 64 * 1024 * 1024)
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }
    private let session: URLSession
    private let disk: ArtworkDiskCache?
    private let readCachedFile: @Sendable (URL) -> NSData?

    init(session: URLSession? = nil, directory: URL? = nil, diskByteLimit: Int = 96 * 1024 * 1024,
         maxConcurrentLoads: Int = 6,
         readCachedFile: @escaping @Sendable (URL) -> NSData? = { try? NSData(contentsOf: $0, options: .mappedIfSafe) },
         writeThumbnail: @escaping @Sendable (Data, URL) throws -> Void = { data, file in
             try data.write(to: file, options: .atomic)
         }) {
        self.session = session ?? Self.makeSession()
        self.readCachedFile = readCachedFile
        disk = (directory ?? Self.defaultDirectory()).map {
            ArtworkDiskCache(directory: $0, byteLimit: diskByteLimit, writeFile: writeThumbnail)
        }
        self.maxConcurrentLoads = max(1, maxConcurrentLoads)
    }

    private static func defaultDirectory() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return caches.appendingPathComponent("ArtworkThumbnails", isDirectory: true)
    }

    /// 縮める大きさ（px）をいくつかの段にそろえる（同じ画像を少し違う大きさで出すときも、覚えたものを使い回す）
    static func bucket(forPoints points: CGFloat, scale: CGFloat = 3) -> Int {
        let demand = points * scale
        let pixels = demand.isNaN ? 0 : Int(min(max(0, demand), 2048).rounded(.up))
        return [64, 96, 160, 240, 360, 540, 800, 1200, 1600, 2048].first { $0 >= pixels } ?? 2048
    }

    /// メモリに覚えている画像（なければ nil。すぐ返る）
    func cached(_ url: URL, pixels: Int) -> UIImage? {
        guard pixels > 0 else { return nil }
        return memory.object(forKey: Self.request(url, pixels: pixels).key)
    }

    func discardDecodedImages() {
        memory.removeAllObjects()
    }

    /// 画像を読む（メモリ → 端末のキャッシュ → 通信の順）。読めなければ nil
    func image(_ url: URL, pixels: Int) async -> UIImage? {
        guard pixels > 0 else { return nil }
        let request = Self.request(url, pixels: pixels)
        if let hit = memory.object(forKey: request.key) { return hit }
        guard !Task.isCancelled else { return nil }
        let key = request.key as String
        let id = UUID()
        let image: UIImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    guard !Task.isCancelled else {
                        continuation.resume(returning: nil)
                        return
                    }
                    if let hit = memory.object(forKey: request.key) ?? writingImages[key] {
                        continuation.resume(returning: hit)
                        return
                    }
                    keepDownload(for: request.url)
                    if let pending = inFlight[key] {
                        pending.subscribers[id] = continuation
                    } else {
                        let pending = Load(url: request.url, pixels: pixels, key: key)
                        pending.subscribers[id] = continuation
                        inFlight[key] = pending
                        loadsByURL[pending.url, default: 0] += 1
                        waitingLoads.append(pending)
                        startWaitingLoads()
                    }
                }
            }
        } onCancel: {
            let subscriber = lock.withLock { () -> Subscriber? in
                guard let pending = inFlight[key], let subscriber = pending.subscribers.removeValue(forKey: id) else { return nil }
                // 未着手の要求を外し、通信中の要求は表示の需要に応じて枠を返す。
                if !pending.hasStarted, pending.subscribers.isEmpty {
                    waitingLoads.remove(pending)
                    removeLoad(pending)
                }
                makeRoomForWaitingArtwork()
                scheduleUnusedDownloadCancellation(for: pending.url)
                return subscriber
            }
            subscriber?.resume(returning: nil)
        }
        return Task.isCancelled ? nil : image
    }

    /// lock を保持している間に空き枠を割り当てる。読み取りと縮小は表示側から分ける。
    private func startWaitingLoads() {
        while let pending = nextWaitingLoad {
            waitingLoads.remove(pending)
            pending.hasStarted = true
            activeLoads += 1
            if pending.isLarge { largeLoads += 1 }
            Task.detached(priority: .userInitiated) { [self] in
                let loaded = await load(pending)
                if let loaded { remember(loaded.image, key: pending.key) }
                let file = loaded?.diskFile
                let writeBytes = file == nil ? 0 : (loaded?.retainedBytes ?? 0)
                let subscribers = lock.withLock {
                    let subscribers = pending.subscribers
                    pending.subscribers.removeAll()
                    if inFlight[pending.key] === pending {
                        removeLoad(pending)
                        releaseDownload(for: pending, decoded: loaded != nil)
                        scheduleUnusedDownloadCancellation(for: pending.url)
                    } else {
                        cancellingLoads -= 1
                    }
                    activeLoads -= 1
                    if file != nil, let loaded {
                        writingImages[pending.key] = loaded.image
                        pendingWriteBytes += writeBytes
                    } else if pending.isLarge {
                        largeLoads -= 1
                    }
                    startWaitingLoads()
                    return subscribers
                }
                subscribers.values.forEach { $0.resume(returning: loaded?.image) }
                if let loaded, let file, let disk {
                    Task.detached(priority: .utility) { [self] in
                        await disk.write(loaded.image, encodedSource: loaded.encodedSource, to: file)
                        lock.withLock {
                            writingImages.removeValue(forKey: pending.key)
                            pendingWriteBytes -= writeBytes
                            if pending.isLarge { largeLoads -= 1 }
                            startWaitingLoads()
                        }
                    }
                }
            }
        }
        makeRoomForWaitingArtwork()
    }

    private var nextWaitingLoad: Load? {
        // 保存を待つあいだも少し先の読み込みを始める。大きな画像が重なるときは通常の同時処理枠に戻す。
        let overlap = pendingWriteBytes < Self.writeOverlapByteLimit ? Self.writeOverlap : 0
        guard activeLoads < maxConcurrentLoads, activeLoads + writingImages.count < maxConcurrentLoads + overlap else { return nil }
        return waitingLoads.first(allowingLarge: largeLoads < Self.largeLoadLimit)
    }

    /// 読み込みを外すときは、ディスクで見つかった場合やキューで取り消した場合も引き継ぎを整理する。
    private func removeLoad(_ pending: Load) {
        inFlight.removeValue(forKey: pending.key)
        let remaining = loadsByURL[pending.url, default: 1] - 1
        loadsByURL[pending.url] = remaining == 0 ? nil : remaining
        if remaining == 0, let download = downloads[pending.url], download.keys.isEmpty {
            handoffBytes -= download.data?.count ?? 0
            downloads.removeValue(forKey: pending.url)
        }
    }

    private func releaseDownload(for pending: Load, decoded: Bool) {
        let url = pending.url
        guard var download = downloads[url], download.id == pending.downloadID else { return }
        download.keys.remove(pending.key)
        download.hasDecodedImage = download.hasDecodedImage || decoded
        if download.keys.isEmpty {
            guard loadsByURL[url] != nil, download.hasDecodedImage, let bytes = download.data?.count,
                  bytes <= Self.handoffByteLimit - handoffBytes else {
                downloads.removeValue(forKey: url)
                return
            }
            handoffBytes += bytes
        }
        downloads[url] = download
    }

    // ダウンロードの参照と取消予約は lock の中で更新する。
    private func keepDownload(for url: URL) {
        guard let cancellation = downloads[url]?.idleCancellation else { return }
        cancellation.cancel()
        downloads[url]?.idleCancellation = nil
    }

    private func isUnused(_ download: Download, at url: URL) -> Bool {
        download.data == nil && download.keys.count == loadsByURL[url]
            && download.keys.allSatisfy { inFlight[$0]?.subscribers.isEmpty == true }
    }

    private func scheduleUnusedDownloadCancellation(for url: URL) {
        guard var download = downloads[url], download.idleCancellation == nil, isUnused(download, at: url) else { return }
        let id = download.id
        download.idleCancellation = Task.detached(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: Self.unusedDownloadGrace) }
            catch { return }
            guard let self else { return }
            self.lock.withLock {
                guard !Task.isCancelled, let download = self.downloads[url], download.id == id,
                      self.isUnused(download, at: url) else { return }
                self.cancelDownload(download, at: url)
            }
        }
        downloads[url] = download
    }

    private func cancelDownload(_ download: Download, at url: URL) {
        downloads.removeValue(forKey: url)
        download.idleCancellation?.cancel()
        for key in download.keys {
            if let pending = inFlight[key] { removeLoad(pending) }
        }
        // 通信が止まってから枠を返し、同時通信の上限を守る。
        cancellingLoads += download.keys.count
        download.task.cancel()
        let waiters = download.waiters
        Task.detached {
            await download.task.value
            waiters.values.forEach { $0.resume(returning: nil) }
        }
    }

    /// 未表示の要求から枠を譲る。必要な別サイズが残っていれば通信を共有し続ける。
    private func makeRoomForWaitingArtwork() {
        guard cancellingLoads == 0, !waitingLoads.isEmpty, nextWaitingLoad == nil else { return }
        let needsLargeSlot = largeLoads >= Self.largeLoadLimit && !waitingLoads.hasThumbnail
        if let (url, download) = downloads.first(where: { url, download in
            isUnused(download, at: url) && (!needsLargeSlot || download.keys.contains { inFlight[$0]?.isLarge == true })
        }) {
            cancelDownload(download, at: url)
            return
        }

        let abandoned = downloads.values.lazy
            .filter { $0.data == nil && $0.keys.count > 1 }
            .flatMap(\.keys)
            .compactMap { self.inFlight[$0] }
            .first { $0.subscribers.isEmpty && (!needsLargeSlot || $0.isLarge) }
        guard let abandoned, let waiter = downloads[abandoned.url]?.waiters.removeValue(forKey: abandoned.key) else { return }
        removeLoad(abandoned)
        releaseDownload(for: abandoned, decoded: false)
        cancellingLoads += 1
        waiter.resume(returning: nil)
        scheduleUnusedDownloadCancellation(for: abandoned.url)
    }

    private func canDecode(_ pending: Load) -> Bool {
        lock.withLock {
            guard inFlight[pending.key] === pending else { return false }
            guard pending.subscribers.isEmpty, loadsByURL[pending.url] == 1,
                  cancellingLoads == 0, !waitingLoads.isEmpty,
                  pending.isLarge || waitingLoads.hasThumbnail || largeLoads < Self.largeLoadLimit else { return true }
            // 同じ画像の再要求が、処理をやめた読み込みに合流しないようにする。
            removeLoad(pending)
            releaseDownload(for: pending, decoded: false)
            cancellingLoads += 1
            return false
        }
    }

    private func load(_ pending: Load) async -> LoadedArtwork? {
        let (url, pixels, key) = (pending.url, pending.pixels, pending.key)
        #if DEBUG
        // 見本のジャケットの読み込みを遅らせる（`DemoTracks.artworkDelay`。スケルトンを確かめる）
        if url.isFileURL, url.lastPathComponent.hasPrefix("demo-artwork-"), let delay = DemoTracks.artworkDelay {
            try? await Task.sleep(for: .seconds(delay))
        }
        #endif
        let file = disk?.directory.appendingPathComponent(Self.fileName(key))
        // キャッシュがなければ、Image I/O を呼び出さずに元画像を読む。
        if let file, let data = readCachedFile(file) {
            guard canDecode(pending) else { return nil }
            if let decoded = Self.decode(data as CFData, pixels: pixels, examineSource: false) {
                disk?.recordAccess(to: file)
                return LoadedArtwork(image: decoded.image)
            }
            // 途中で壊れた縮小画像は捨て、同じ要求で元画像から作り直す。
            try? FileManager.default.removeItem(at: file)
        }

        guard canDecode(pending) else { return nil }
        if url.isFileURL {
            guard let image = Self.downsample(file: url, pixels: pixels) else { return nil }
            return LoadedArtwork(image: image, diskFile: file)
        }

        guard let data = await sourceData(for: pending),
              canDecode(pending),
              let decoded = Self.decode(data as CFData, pixels: pixels,
                                        examineSource: file != nil && Self.isArtworkCDN(url)) else { return nil }
        return LoadedArtwork(image: decoded.image, diskFile: file, encodedSource: decoded.canStoreSource ? data : nil)
    }

    private func sourceData(for pending: Load) async -> Data? {
        let (url, key) = (pending.url, pending.key)
        return await withCheckedContinuation { continuation in
            lock.withLock {
                if var running = downloads[url] {
                    if running.keys.isEmpty { handoffBytes -= running.data?.count ?? 0 }
                    pending.downloadID = running.id
                    running.keys.insert(key)
                    if let data = running.data { continuation.resume(returning: data) }
                    else { running.waiters[key] = continuation }
                    downloads[url] = running
                } else {
                    let id = UUID()
                    let task = Task.detached(priority: .userInitiated) { [self] in
                        let data = await downloadSource(url)
                        finishDownload(url, id: id, data: data)
                    }
                    pending.downloadID = id
                    downloads[url] = Download(id: id, task: task, keys: [key], waiters: [key: continuation])
                }
                makeRoomForWaitingArtwork()
            scheduleUnusedDownloadCancellation(for: url)
            }
        }
    }

    private func finishDownload(_ url: URL, id: UUID, data: Data?) {
        let waiters = lock.withLock { () -> [String: SourceWaiter] in
            guard var download = downloads[url], download.id == id else { return [:] }
            let waiters = download.waiters
            download.idleCancellation?.cancel()
            download.idleCancellation = nil
            if let data {
                download.data = data
                download.waiters = [:]
                downloads[url] = download
            } else {
                downloads.removeValue(forKey: url)
            }
            return waiters
        }
        waiters.values.forEach { $0.resume(returning: data) }
    }

    private func downloadSource(_ url: URL) async -> Data? {
        guard let (data, response) = try? await session.data(from: url), !Task.isCancelled else { return nil }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
        return data
    }

    private func remember(_ image: UIImage, key: String) {
        guard let bitmap = image.cgImage else { return }
        memory.setObject(image, forKey: key as NSString, cost: bitmap.bytesPerRow * bitmap.height)
    }

    /// 画像を pixels 四方に収まるよう縮めて開く（開いた形で持つので、出すときに開き直さない）
    static func downsample(_ data: Data, pixels: Int) -> UIImage? {
        decode(data as CFData, pixels: pixels, examineSource: false)?.image
    }

    static func downsample(file: URL, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = thumbnail(source, pixels: pixels) else { return nil }
        return UIImage(cgImage: image)
    }

    private static func thumbnail(_ source: CGImageSource, pixels: Int) -> CGImage? {
        guard pixels > 0 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ] as CFDictionary)
    }

    private static func decode(_ data: CFData, pixels: Int, examineSource: Bool) -> (image: UIImage, canStoreSource: Bool)? {
        guard pixels > 0,
              let source = CGImageSourceCreateWithData(data, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = thumbnail(source, pixels: pixels) else { return nil }
        let canStoreSource: Bool
        if examineSource, CFDataGetLength(data) <= 1024 * 1024, CGImageSourceGetCount(source) == 1,
           let type = CGImageSourceGetType(source) as String?,
           type == UTType.jpeg.identifier || type == UTType.png.identifier,
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
           let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
           let height = properties[kCGImagePropertyPixelHeight as String] as? Int {
            // CDN が既に必要な寸法を返した JPEG/PNG は、同じ画像を圧縮し直さない。
            canStoreSource = max(width, height) <= pixels
        } else {
            canStoreSource = false
        }
        return (UIImage(cgImage: image), canStoreSource)
    }

    /// Apple Music のジャケットの URL を、pixels の大きさの画像の URL に書き換える（…/600x600bb.jpg → …/160x160bb.jpg）
    static func sized(_ url: URL, pixels: Int) -> URL {
        guard isArtworkCDN(url),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let dimensions = dimensions(in: components.path) else { return url }
        let longest = Double(max(dimensions.width, dimensions.height))
        let width = max(1, Int(exactly: (Double(dimensions.width) / longest * Double(pixels)).rounded()) ?? pixels)
        let height = max(1, Int(exactly: (Double(dimensions.height) / longest * Double(pixels)).rounded()) ?? pixels)
        components.path = (components.path as NSString).replacingCharacters(in: dimensions.range, with: "\(width)x\(height)")
        return components.url ?? url
    }

    private static func isArtworkCDN(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "mzstatic.com" || host.hasSuffix(".mzstatic.com")
    }

    /// 非正方形の写真を fill で出す場合も、切り抜いたあとに必要な画素数を確保する。
    static func pixels(for url: URL?, width: CGFloat, height: CGFloat, scale: CGFloat, fills: Bool = true) -> Int {
        var longest = max(width, height)
        if fills, let url, let dimensions = dimensions(in: url.path) {
            let aspect = CGFloat(dimensions.width) / CGFloat(dimensions.height)
            longest = aspect >= 1 ? max(width, height * aspect) : max(height, width / aspect)
        }
        return bucket(forPoints: longest, scale: scale)
    }

    private struct Dimensions {
        let width: Int
        let height: Int
        let range: NSRange
    }

    private final class ParsedDimensions {
        let value: Dimensions?
        init(_ value: Dimensions?) { self.value = value }
    }

    private static let dimensionsByPath: NSCache<NSString, ParsedDimensions> = {
        let cache = NSCache<NSString, ParsedDimensions>()
        cache.countLimit = 1024
        return cache
    }()

    private static func dimensions(in path: String) -> Dimensions? {
        let key = path as NSString
        if let found = dimensionsByPath.object(forKey: key) { return found.value }
        let value = parseDimensions(in: path)
        dimensionsByPath.setObject(ParsedDimensions(value), forKey: key)
        return value
    }

    private static func parseDimensions(in path: String) -> Dimensions? {
        guard let match = path.range(of: #"/\d+x\d+(?=[^/]*\.(?:jpg|jpeg|png|webp)$)"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let digits = path[path.index(after: match.lowerBound)..<match.upperBound]
        let parts = digits.split(whereSeparator: { $0 == "x" || $0 == "X" })
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]), width > 0, height > 0 else { return nil }
        let range = NSRange(path.index(after: match.lowerBound)..<match.upperBound, in: path)
        return Dimensions(width: width, height: height, range: range)
    }

    private static func request(_ url: URL, pixels: Int) -> Request {
        let lookup = storageKey(url, pixels) as NSString
        if let found = requests.object(forKey: lookup) { return found }
        let source = sized(url, pixels: pixels)
        let request = Request(url: source, key: storageKey(source, pixels) as NSString)
        requests.setObject(request, forKey: lookup)
        return request
    }

    private static func storageKey(_ source: URL, _ pixels: Int) -> String { "v2|\(pixels)|\(source.absoluteString)" }

    private static func fileName(_ key: String) -> String {
        // URL をそのまま名前にすると長すぎるので、短い印にする（同じキーなら同じ名前）
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16) + ".image"
    }
}

/// 縮小画像の書き込みと整理を直列に行う。
private actor ArtworkDiskCache {
    // NSCache は読取側と整理側から安全に使える。件数も制限しておく。
    private final class AccessTimes: @unchecked Sendable {
        let values: NSCache<NSString, NSDate> = {
            let cache = NSCache<NSString, NSDate>()
            cache.countLimit = 1024
            return cache
        }()
    }

    let directory: URL
    private let byteLimit: Int
    private let writeFile: @Sendable (Data, URL) throws -> Void
    private let accessTimes = AccessTimes()
    private var bytesUntilPrune = 0
    private var preparedDirectory = false

    init(directory: URL, byteLimit: Int, writeFile: @escaping @Sendable (Data, URL) throws -> Void) {
        self.directory = directory
        self.byteLimit = byteLimit
        self.writeFile = writeFile
    }

    /// 読み込みをディスクへの書き込みの完了待ちにしない。
    nonisolated func recordAccess(to file: URL) {
        accessTimes.values.setObject(Date.now as NSDate, forKey: file.lastPathComponent as NSString)
    }

    func write(_ image: UIImage, encodedSource: Data?, to file: URL) {
        guard byteLimit > 0, let data = encodedSource ?? Self.encode(image), data.count <= byteLimit else { return }
        do {
            if !preparedDirectory {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                preparedDirectory = true
            }
            try writeFile(data, file)
        } catch {
            preparedDirectory = false
            return
        }
        bytesUntilPrune -= data.count
        if bytesUntilPrune <= 0 { prune(keeping: file) }
    }

    private static func encode(_ image: UIImage) -> Data? {
        let alpha = image.cgImage?.alphaInfo
        let transparent = alpha == .first || alpha == .last || alpha == .premultipliedFirst || alpha == .premultipliedLast
        return transparent ? image.pngData() : image.jpegData(compressionQuality: 0.9)
    }

    private func prune(keeping file: URL) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        let thumbnails = files.compactMap { url -> (url: URL, size: Int, lastUsed: Date)? in
            guard url.pathExtension == "image", let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, let size = values.fileSize else { return nil }
            let lastRead = accessTimes.values.object(forKey: url.lastPathComponent as NSString).map { $0 as Date } ?? .distantPast
            return (url, size, max(values.contentModificationDate ?? .distantPast, lastRead))
        }
        var total = thumbnails.reduce(0) { $0 + $1.size }
        if total > byteLimit {
            let target = byteLimit - byteLimit / 5
            for item in thumbnails.sorted(by: { $0.lastUsed < $1.lastUsed }) where total > target && item.url != file {
                do {
                    try FileManager.default.removeItem(at: item.url)
                    accessTimes.values.removeObject(forKey: item.url.lastPathComponent as NSString)
                    total -= item.size
                } catch { continue }
            }
        }
        bytesUntilPrune = max(1, byteLimit - total)
    }
}
