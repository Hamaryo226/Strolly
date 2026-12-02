import SwiftUI

/// URL画像の取得・縮小デコードを表示枠と画面の倍率に合わせる。
/// `.resizable()` で大きい元画像を描画時に縮めるだけ、という経路を作らない。
struct SizedArtworkImage<Content: View>: View {
    let url: URL?
    var pixels: Int? = nil
    var fills = true
    @ViewBuilder let content: (AsyncImagePhase) -> Content
    @Environment(\.displayScale) private var displayScale
    @State private var loaded: Loaded?

    private struct Request: Hashable { let url: URL?; let pixels: Int }
    private struct Loaded { let request: Request; let image: UIImage? }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let visibleURL = size.width > 0 && size.height > 0 ? url : nil
            let request = Request(url: visibleURL, pixels: pixels ?? ArtworkCache.pixels(for: visibleURL, width: size.width,
                                                                                        height: size.height, scale: displayScale, fills: fills))
            // 読み込み中の内容が EmptyView でも、取得タスクの表示枠を残す。
            ZStack { content(phase(for: request)) }
                .frame(width: size.width, height: size.height)
                .task(id: request) {
                    guard let url = request.url else { return }
                    let image = await ArtworkCache.shared.image(url, pixels: request.pixels)
                    guard !Task.isCancelled else { return }
                    loaded = Loaded(request: request, image: image)
                }
        }
    }

    private func phase(for request: Request) -> AsyncImagePhase {
        guard let url = request.url else { return .empty }
        if loaded?.request == request, let image = loaded?.image { return .success(Image(uiImage: image)) }
        if let image = ArtworkCache.shared.cached(url, pixels: request.pixels) { return .success(Image(uiImage: image)) }
        // 回転・レイアウト変更時は、必要な解像度が届くまで同じ絵の既存画像を保つ。
        if loaded?.request.url == request.url, let image = loaded?.image { return .success(Image(uiImage: image)) }
        guard loaded?.request == request else { return .empty }
        return .failure(URLError(.cannotDecodeContentData))
    }
}
