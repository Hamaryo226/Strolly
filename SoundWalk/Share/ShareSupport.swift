import SwiftUI
import UIKit

/// 共有の画像の形
enum ShareCardFormat: String, CaseIterable, Identifiable {
    /// 縦長（Instagram などのストーリーズ。1080×1920）
    case story
    /// 正方形（投稿・メッセージ。1080×1080）
    case square

    var id: Self { self }

    var label: String {
        switch self {
        case .story: return "ストーリーズ"
        case .square: return "正方形"
        }
    }

    /// 画像の大きさ（ポイント。3倍で書き出す）
    var size: CGSize {
        switch self {
        case .story: return CGSize(width: 360, height: 640)
        case .square: return CGSize(width: 360, height: 360)
        }
    }
}

/// 共有の画像の色の作り
enum ShareCardStyle: String, CaseIterable, Identifiable {
    /// ジャケットを大きくぼかした背景（プレイヤーの没入表示と同じ作り）
    case artwork
    /// 白い紙の上に（地図も昼の色）
    case light
    /// 黒の上に（地図も夜の色）
    case dark

    var id: Self { self }

    var label: String {
        switch self {
        case .artwork: return "ジャケット"
        case .light: return "ライト"
        case .dark: return "ダーク"
        }
    }

    /// 文字を白にするか
    var isDark: Bool { self != .light }
    var foreground: Color { isDark ? .white : Color(white: 0.08) }
    var secondary: Color { foreground.opacity(isDark ? 0.68 : 0.58) }
    /// 文字や小さな部品を載せる板
    var plate: Color { isDark ? .white.opacity(0.1) : .black.opacity(0.05) }
}

struct ShareCardRenderSelection: Equatable {
    struct Map: Hashable {
        let format: ShareCardFormat
        let isDark: Bool
    }

    let format: ShareCardFormat
    let style: ShareCardStyle

    var map: Map { Map(format: format, isDark: style.isDark) }

    struct Image {
        let selection: ShareCardRenderSelection
        let scale: CGFloat
        let image: UIImage
    }
}

enum ShareCardRenderSource: String {
    case music, walk, recap
}

/// 共有の画像を書き出す。画面と同じ SwiftUI のカードを、決まった大きさ・3倍の細かさで描く。
/// ImageRenderer は素材（Material）や読み込み中の画像を描かないので、カードには読み終えた UIImage だけを渡す
enum ShareCardRenderer {
    static let exportScale: CGFloat = 3

    static func previewScale(fitting size: CGSize, format: ShareCardFormat, displayScale: CGFloat) -> CGFloat? {
        let card = format.size
        let height = min(size.height, size.width * card.height / card.width)
        let pixels = (height * displayScale).rounded(.up)
        guard pixels > 0, pixels.isFinite else { return nil }
        return min(pixels / card.height, exportScale)
    }

    @MainActor
    static func image(_ content: some View, format: ShareCardFormat, scale: CGFloat = exportScale) -> UIImage? {
        let size = format.size
        let renderer = ImageRenderer(content: content.frame(width: size.width, height: size.height))
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = scale
        renderer.isOpaque = true
        return renderer.uiImage
    }

    #if DEBUG
    private static let profilesRasters = ProcessInfo.processInfo.arguments.contains("--profile-share-cards")

    @MainActor
    static func profile(_ image: UIImage, source: ShareCardRenderSource, purpose: String,
                        selection: ShareCardRenderSelection) {
        guard profilesRasters, let bitmap = image.cgImage else { return }
        AppEventLog.record("shareCardRaster", "source=\(source.rawValue) purpose=\(purpose) format=\(selection.format.rawValue) style=\(selection.style.rawValue) width=\(bitmap.width) height=\(bitmap.height) bytes=\(bitmap.bytesPerRow * bitmap.height)")
    }
    #endif
}

/// 共有の画像の色の元（ジャケットの平均の色。ジャケットがなければ、名前から決まる色）
enum ShareTint {
    static func color(of image: UIImage?, fallbackKey: String) -> Color {
        if let image, let color = average(image) { return Color(uiColor: color) }
        // 同じ名前なら毎回同じ色（hashValue は起動ごとに変わるので使わない）
        let key = fallbackKey.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return RoutePalette.color(at: key)
    }

    /// 明るさを factor 倍にした色（iOS 17 では Color.mix が使えないので）
    static func darker(_ color: Color, by factor: CGFloat) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: hue, saturation: saturation, brightness: brightness * factor)
    }

    /// 背景のグラデーションに使う4つの色。ジャケットを 12×12 に縮め、鮮やかでほどよい明るさの色から、
    /// 色合いか明るさが離れたものを選ぶ（平均の色だと、赤い髪と白い背景のようなジャケットでくすんだ灰色になる）。
    /// 足りなければ、選んだ色の明るさ違いで埋める。ジャケットがなければ tint から
    static func palette(of image: UIImage?, tint: Color) -> [Color] {
        var picked: [(hue: CGFloat, saturation: CGFloat, brightness: CGFloat)] = []
        if let cg = image?.cgImage, let colors = pixels(cg, side: 12) {
            let pixels = colors.map { color -> (hue: CGFloat, saturation: CGFloat, brightness: CGFloat, score: CGFloat) in
                var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                color.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
                // 鮮やかで、暗すぎず明るすぎない色ほど高い
                return (h, sat, b, sat * (1 - abs(b - 0.6)))
            }
            for pixel in pixels.sorted(by: { $0.score > $1.score }) where picked.count < 4 {
                // 同じ色合いでも明るさが違えば別の色として選ぶ（赤だけのジャケットに、無理に別の色合いを混ぜない）
                let far = picked.allSatisfy {
                    min(abs($0.hue - pixel.hue), 1 - abs($0.hue - pixel.hue)) * 2 + abs($0.brightness - pixel.brightness) > 0.14
                }
                if far && pixel.saturation > 0.18 { picked.append((pixel.hue, pixel.saturation, pixel.brightness)) }
            }
        }
        if picked.isEmpty {
            var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(tint).getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
            picked = [(h, sat, b)]
        }
        // 足りない分は、いちばん鮮やかな色の色合いを少しずらして明るさを変えたもの
        let base = picked[0]
        while picked.count < 4 {
            let n = CGFloat(picked.count)
            picked.append(((base.hue + 0.04 * n).truncatingRemainder(dividingBy: 1), base.saturation * 0.9, base.brightness * (1 - 0.18 * n)))
        }
        return picked.map {
            Color(hue: $0.hue, saturation: min($0.saturation * 1.25, 1), brightness: min(max($0.brightness, 0.4), 0.85))
        }
    }

    /// 画像の下の bottom の割合の所が明るいか（上に載せる文字を黒にするか）
    static func isBright(_ image: UIImage, bottom: CGFloat) -> Bool {
        guard let cg = image.cgImage else { return false }
        let height = CGFloat(cg.height)
        let rect = CGRect(x: 0, y: height * (1 - bottom), width: CGFloat(cg.width), height: height * bottom)
        guard let cropped = cg.cropping(to: rect), let color = pixels(cropped, side: 1)?.first else { return false }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.299 * r + 0.587 * g + 0.114 * b > 0.62
    }

    /// 1×1 に縮めて描いた色（暗すぎ・明るすぎる色は、背景に使いやすい明るさに寄せる）
    private static func average(_ image: UIImage) -> UIColor? {
        guard let cg = image.cgImage, let color = pixels(cg, side: 1)?.first else { return nil }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return UIColor(hue: hue, saturation: min(saturation * 1.3, 1), brightness: min(max(brightness, 0.35), 0.8), alpha: 1)
    }

    /// 画像を side×side に縮めた画素の色。並びの決まった（赤・緑・青・透明の順の）入れ物に描いてから読む
    /// （UIGraphicsImageRenderer の画像は青・緑・赤の順のことがあり、そのまま読むと赤と青が入れ替わる）
    private static func pixels(_ image: CGImage, side: Int) -> [UIColor]? {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        return (0..<(side * side)).map { i in
            UIColor(red: CGFloat(bytes[i * 4]) / 255, green: CGFloat(bytes[i * 4 + 1]) / 255,
                    blue: CGFloat(bytes[i * 4 + 2]) / 255, alpha: 1)
        }
    }
}

/// 共有の画像のジャケットを読む。記録の URL が読めない（URL がない・musicKit:// のように MusicKit の部品でしか描けない）ときは、
/// 曲の ID で Apple Music のカタログ（MusicKit）から画像の URL を読み直す。以前の Spotify の曲（ID が数字でない）は読み直さない
enum ShareArtworkLoader {
    /// ArtworkCache で読める URL か
    static func isUsable(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == "https" || url.scheme == "http" || url.isFileURL
    }

    static func image(_ url: URL?, trackID: String?, pixels: Int) async -> UIImage? {
        if let url, isUsable(url), let image = await ArtworkCache.shared.image(url, pixels: pixels) { return image }
        guard let url = await catalogURL(trackID: trackID) else { return nil }
        return await ArtworkCache.shared.image(url, pixels: pixels)
    }

    /// カタログの曲のジャケットの URL
    static func catalogURL(trackID: String?) async -> URL? {
        guard let trackID, MusicLinks.isCatalogID(trackID),
              let url = try? await AppleMusicCatalog.shared.song(id: trackID).artwork?.url(width: 600, height: 600),
              url.scheme == "https" else { return nil }
        return url
    }
}

/// ジャケットがないときの絵（色の板に記号。曲名の色で塗るので、曲ごとに違って見える）
struct ShareArtworkPlaceholder: View {
    let tint: Color
    var symbol = "music.note"
    var side: CGFloat

    var body: some View {
        ZStack {
            LinearGradient(colors: [tint, ShareTint.darker(tint, by: 0.65)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: symbol)
                .font(.system(size: side * 0.36, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
        }
        .frame(width: side, height: side)
    }
}

/// 共有シートを出す（画像と、あればリンク）。共有シートの上の見出しには、画像と名前を出す
@MainActor
enum ActivityShare {
    static func present(video: URL, title: String, url: URL?) {
        // プレビュー側の一時ファイルが閉じられても、共有先の読み取りが終わるまでは別コピーを保つ。
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("Strolly-\(UUID().uuidString).mp4")
        do { try FileManager.default.copyItem(at: video, to: copy) } catch { TopBanner.shared.error("共有する動画を準備できませんでした。"); return }
        present(temporaryFile: copy, title: title, link: url)
    }

    /// 共有先がファイルを読み終えるまで、エクスポートした一時ファイルを残す。
    static func present(temporaryFile file: URL, removing directory: URL? = nil, title: String? = nil, link: URL? = nil) {
        let cleanup = directory ?? file
        var items: [Any] = [file]
        if let link { items.append(link) }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let title { controller.setValue(title, forKey: "subject") }
        controller.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: cleanup) }
        guard let top = ShareSheetPresenter.top else { try? FileManager.default.removeItem(at: cleanup); return }
        controller.popoverPresentationController?.sourceView = top.view
        controller.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 80, width: 1, height: 1)
        top.present(controller, animated: true)
    }

    static func present(image: UIImage, title: String, url: URL?) {
        guard let top = ShareSheetPresenter.top else { return }
        var items: [Any] = [ShareImageSource(image: image, title: title, url: url)]
        if let url { items.append(url) }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = top.view
        controller.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 80,
                                                                      width: 1, height: 1)
        top.present(controller, animated: true)
    }
}

/// 共有の画像の確かめる画面を、いま前に出ている画面の上に出す。
/// プレイヤーや「…」のメニューなど、シートの状態を持たない所からも出せるよう、UIKit で上に重ねる
@MainActor
enum ShareSheetPresenter {
    static var top: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var controller = scene?.keyWindow?.rootViewController
        while let next = controller?.presentedViewController, !next.isBeingDismissed { controller = next }
        return controller
    }

    /// content には閉じる処理を渡す（UIKit で出した画面は、SwiftUI の dismiss では閉じないことがある）
    static func present<Content: View>(@ViewBuilder _ content: (_ close: @escaping () -> Void) -> Content) {
        guard let top else { return }
        let box = WeakBox()
        let host = UIHostingController(rootView: content { box.controller?.dismiss(animated: true) })
        box.controller = host
        host.modalPresentationStyle = .pageSheet
        host.sheetPresentationController?.detents = [.large()]
        host.sheetPresentationController?.prefersGrabberVisible = true
        top.present(host, animated: true)
    }

    private final class WeakBox {
        weak var controller: UIViewController?
    }
}

/// 確かめる画面の真ん中に出す、書き出した画像（影を付けて浮かせる）
struct ShareCardPreviewImage: View {
    let image: UIImage?
    let format: ShareCardFormat

    var body: some View {
        let size = format.size
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .transition(.opacity)
            } else {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.quaternary)
                ProgressView()
            }
        }
        .aspectRatio(size.width / size.height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 24, y: 12)
        .animation(.easeInOut(duration: 0.2), value: image)
        .accessibilityLabel("共有する画像のプレビュー")
    }
}

/// 確かめる画面の形と色を選ぶ所（形はセグメント、色は丸い見本）
struct ShareCardOptions: View {
    @Binding var format: ShareCardFormat
    @Binding var style: ShareCardStyle
    /// ジャケットの色の見本
    let tint: Color

    var body: some View {
        VStack(spacing: 14) {
            Picker("形", selection: $format) {
                ForEach(ShareCardFormat.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 18) {
                ForEach(ShareCardStyle.allCases) { option in
                    Button { style = option } label: {
                        VStack(spacing: 6) {
                            swatch(option)
                                .frame(width: 40, height: 40)
                                .clipShape(Circle())
                                .overlay { Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
                                .padding(3)
                                .overlay { Circle().strokeBorder(style == option ? Color.accentColor : .clear, lineWidth: 2) }
                            Text(option.label).font(.caption).foregroundStyle(style == option ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(style == option ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder
    private func swatch(_ option: ShareCardStyle) -> some View {
        switch option {
        case .artwork: LinearGradient(colors: [tint, ShareTint.darker(tint, by: 0.5)], startPoint: .top, endPoint: .bottom)
        case .light: Color(white: 0.96)
        case .dark: Color(white: 0.1)
        }
    }
}
