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
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 64 * 1024 * 1024)
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }()
    private let directory: URL? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("ArtworkThumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// 縮める大きさ（px）をいくつかの段にそろえる（同じ画像を少し違う大きさで出すときも、覚えたものを使い回す）
    static func bucket(forPoints points: CGFloat, scale: CGFloat = 3) -> Int {
        let pixels = Int((points * scale).rounded(.up))
        return [96, 160, 240, 360, 540, 800, 1200].first { $0 >= pixels } ?? 1200
    }

    /// メモリに覚えている画像（なければ nil。すぐ返る）
    func cached(_ url: URL, pixels: Int) -> UIImage? {
        memory.object(forKey: Self.key(url, pixels) as NSString)
    }

    /// 画像を読む（メモリ → 端末のキャッシュ → 通信の順）。読めなければ nil
    func image(_ url: URL, pixels: Int) async -> UIImage? {
        let key = Self.key(url, pixels)
        if let hit = memory.object(forKey: key as NSString) { return hit }
        let task: Task<UIImage?, Never> = lock.withLock {
            if let running = inFlight[key] { return running }
            let running = Task.detached(priority: .userInitiated) { [self] in await load(url, pixels: pixels, key: key) }
            inFlight[key] = running
            return running
        }
        let image = await task.value
        lock.withLock { inFlight[key] = nil }
        return image
    }

    private func load(_ url: URL, pixels: Int, key: String) async -> UIImage? {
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
        if !fromDisk, let file, let jpeg = image.jpegData(compressionQuality: 0.85) {
            try? jpeg.write(to: file, options: .atomic)
        }
        return image
    }

    /// 画像を pixels 四方に収まるよう縮めて開く（開いた形で持つので、出すときに開き直さない）
    private static func downsample(_ data: Data, pixels: Int) -> UIImage? {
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
        let text = url.absoluteString
        guard url.host?.contains("mzstatic.com") == true,
              let range = text.range(of: #"/\d+x\d+[a-z]*\.(jpg|jpeg|png|webp)$"#, options: .regularExpression) else { return url }
        return URL(string: text.replacingCharacters(in: range, with: "/\(pixels)x\(pixels)bb.jpg")) ?? url
    }

    private static func key(_ url: URL, _ pixels: Int) -> String { "\(pixels)|\(url.absoluteString)" }

    private static func fileName(_ key: String) -> String {
        // URL をそのまま名前にすると長すぎるので、短い印にする（同じキーなら同じ名前）
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16) + ".jpg"
    }
}
