import SwiftUI

enum ArtworkLoadingPhase {
    case empty
    case success(ArtworkImageSurface)
    case failure
}

/// 正方形のジャケットを表示し、画面から消えたら描画に使った画像を解放する。
struct ArtworkLoadingView<Content: View>: View {
    let url: URL?
    let pixels: Int
    var animation: Animation? = nil
    @ViewBuilder let content: (ArtworkLoadingPhase) -> Content
    @StateObject private var display = ArtworkDisplay()

    var body: some View {
        let request = display.isVisible ? url.map { ArtworkImageRequest(url: $0, pixels: pixels) } : nil
        ZStack { content(phase(for: request)) }
            .onAppear {
                if !display.isVisible { display.isVisible = true }
            }
            .onDisappear {
                display.isVisible = false
                display.clear()
            }
            .task(id: request) {
                guard !Task.isCancelled else { return }
                guard let request else { display.clear(); return }
                if display.loaded?.request.url != request.url { display.loaded = nil }
                if let hit = ArtworkCache.shared.cached(request.url, pixels: request.pixels) {
                    display.loaded = .init(request: request, image: hit)
                    return
                }
                let image = await ArtworkCache.shared.image(request.url, pixels: request.pixels)
                guard !Task.isCancelled, display.isVisible else { return }
                withAnimation(animation) { display.loaded = .init(request: request, image: image) }
            }
    }

    private func phase(for request: ArtworkImageRequest?) -> ArtworkLoadingPhase {
        guard let request else { return .empty }
        if display.image(for: request) != nil {
            return .success(ArtworkImageSurface(display: display, request: request))
        }
        return display.loaded?.request == request ? .failure : .empty
    }
}

fileprivate struct ArtworkImageRequest: Hashable {
    let url: URL
    let pixels: Int
}

@MainActor
fileprivate final class ArtworkDisplay: ObservableObject {
    struct Loaded {
        let request: ArtworkImageRequest
        let image: UIImage?
    }

    @Published var loaded: Loaded?
    @Published var isVisible = true
    weak var surface: UIImageView?

    func image(for request: ArtworkImageRequest) -> UIImage? {
        guard isVisible else { return nil }
        if loaded?.request == request, let image = loaded?.image { return image }
        if let hit = ArtworkCache.shared.cached(request.url, pixels: request.pixels) { return hit }
        return loaded?.request.url == request.url ? loaded?.image : nil
    }

    func clear() {
        // ナビゲーションが前の描画ツリーを保持していても、そこで使った画像を手放す。
        surface?.image = nil
        surface?.layer.contents = nil
        if loaded != nil { loaded = nil }
    }
}

struct ArtworkImageSurface: UIViewRepresentable {
    fileprivate let display: ArtworkDisplay
    fileprivate let request: ArtworkImageRequest

    var swiftUIImage: Image? { display.image(for: request).map(Image.init(uiImage:)) }

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        display.surface = view
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        let image = display.image(for: request)
        if view.image !== image { view.image = image }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    static func dismantleUIView(_ view: UIImageView, coordinator: ()) {
        view.image = nil
        view.layer.contents = nil
    }
}
