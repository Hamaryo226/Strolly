import ImageIO
import UIKit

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

    private let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private let lock = NSLock()
    private struct Pending { let id: UUID; let task: Task<UIImage?, Never> }
    private var inFlight: [String: Pending] = [:]
    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 64 * 1024 * 1024)
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }
    private let session: URLSession
    private let directory: URL?

    init(session: URLSession? = nil, directory: URL? = nil) {
        self.session = session ?? Self.makeSession()
        self.directory = directory ?? Self.defaultDirectory()
    }

    private static func defaultDirectory() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("ArtworkThumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// 縮める大きさ（px）をいくつかの段にそろえる（同じ画像を少し違う大きさで出すときも、覚えたものを使い回す）
    static func bucket(forPoints points: CGFloat, scale: CGFloat = 3) -> Int {
        let pixels = Int((points * scale).rounded(.up))
        return [64, 96, 160, 240, 360, 540, 800, 1200, 1600, 2048].first { $0 >= pixels } ?? 2048
    }

    /// メモリに覚えている画像（なければ nil。すぐ返る）
    func cached(_ url: URL, pixels: Int) -> UIImage? {
        memory.object(forKey: Self.key(url, pixels) as NSString)
    }

    /// 画像を読む（メモリ → 端末のキャッシュ → 通信の順）。読めなければ nil
    func image(_ url: URL, pixels: Int) async -> UIImage? {
        let key = Self.key(url, pixels)
        if let hit = memory.object(forKey: key as NSString) { return hit }
        guard !Task.isCancelled else { return nil }
        let pending: Pending = lock.withLock {
            if let running = inFlight[key] { return running }
            let id = UUID()
            let running = Task.detached(priority: .userInitiated) { [self] () -> UIImage? in
                let image: UIImage?
                if let hit = memory.object(forKey: key as NSString) { image = hit }
                else { image = await load(url, pixels: pixels, key: key) }
                lock.withLock { if inFlight[key]?.id == id { inFlight[key] = nil } }
                return image
            }
            let pending = Pending(id: id, task: running)
            inFlight[key] = pending
            return pending
        }
        // 画面が閉じたり待ち時間を過ぎたら、その呼び出しだけをすぐ解放する。
        // 他の表示先も待っている共有要求は止めず、完了時にキャッシュへ残す。
        let waiter = ArtworkImageWaiter()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiter.attach(continuation)
                Task { waiter.finish(await pending.task.value) }
            }
        } onCancel: { waiter.finish(nil) }
    }

    private func load(_ url: URL, pixels: Int, key: String) async -> UIImage? {
        #if DEBUG
        // 見本のジャケットの読み込みを遅らせる（`DemoTracks.artworkDelay`。スケルトンを確かめる）
        if url.isFileURL, url.lastPathComponent.hasPrefix("demo-artwork-"), let delay = DemoTracks.artworkDelay {
            try? await Task.sleep(for: .seconds(delay))
        }
        #endif
        let file = directory?.appendingPathComponent(Self.fileName(key))
        var data: Data?
        if let file { data = try? Data(contentsOf: file) }
        let fromDisk = data != nil
        if data == nil {
            if url.isFileURL {
                data = try? Data(contentsOf: url)
            } else {
                data = try? await session.data(from: Self.sized(url, pixels: pixels)).0
            }
        }
        guard let data, let image = Self.downsample(data, pixels: pixels) else { return nil }
        memory.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        if !fromDisk, let file, let encoded = Self.encodedForDisk(image) {
            try? encoded.write(to: file, options: .atomic)
        }
        return image
    }

    private static func encodedForDisk(_ image: UIImage) -> Data? {
        let alpha = image.cgImage?.alphaInfo
        let transparent = alpha == .first || alpha == .last || alpha == .premultipliedFirst || alpha == .premultipliedLast
        return transparent ? image.pngData() : image.jpegData(compressionQuality: 0.9)
    }

    /// 画像を pixels 四方に収まるよう縮めて開く（開いた形で持つので、出すときに開き直さない）
    static func downsample(_ data: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixels,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// Apple Music のジャケットの URL を、pixels の大きさの画像の URL に書き換える（…/600x600bb.jpg → …/160x160bb.jpg）
    static func sized(_ url: URL, pixels: Int) -> URL {
        guard let host = url.host?.lowercased(), host.hasSuffix(".mzstatic.com") || host == "mzstatic.com",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let dimensions = dimensions(in: components.path) else { return url }
        let longest = Double(max(dimensions.width, dimensions.height))
        let width = max(1, Int((Double(dimensions.width) / longest * Double(pixels)).rounded()))
        let height = max(1, Int((Double(dimensions.height) / longest * Double(pixels)).rounded()))
        components.path = (components.path as NSString).replacingCharacters(in: dimensions.range, with: "\(width)x\(height)")
        return components.url ?? url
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

    private static func dimensions(in path: String) -> (width: Int, height: Int, range: NSRange)? {
        guard let match = path.range(of: #"/\d+x\d+(?=[^/]*\.(?:jpg|jpeg|png|webp)$)"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let digits = path[path.index(after: match.lowerBound)..<match.upperBound]
        let parts = digits.split(separator: "x")
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]), width > 0, height > 0 else { return nil }
        let range = NSRange(path.index(after: match.lowerBound)..<match.upperBound, in: path)
        return (width, height, range)
    }

    private static func key(_ url: URL, _ pixels: Int) -> String { "v2|\(pixels)|\(sized(url, pixels: pixels).absoluteString)" }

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

private final class ArtworkImageWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UIImage?, Never>?
    private var completed = false
    private var image: UIImage?

    func attach(_ continuation: CheckedContinuation<UIImage?, Never>) {
        let done = lock.withLock {
            if completed { return true }
            self.continuation = continuation
            return false
        }
        if done { continuation.resume(returning: image) }
    }

    func finish(_ image: UIImage?) {
        let pending = lock.withLock { () -> CheckedContinuation<UIImage?, Never>? in
            guard !completed else { return nil }
            completed = true
            self.image = image
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: image)
    }
}
