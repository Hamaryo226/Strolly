import SwiftUI

@main struct PerformanceFixture: App {
    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("--retain-visible-artwork") {
                ArtworkRetentionFixture()
            } else if ProcessInfo.processInfo.arguments.contains("--reveal-artwork") {
                ArtworkRevealFixture()
            } else {
                FixtureRoot()
            }
        }
    }
}

private struct ArtworkRetentionFixture: View {
    @State private var originalImages: [WeakImage] = []
    @State private var detail = false
    @State private var report = ""
    @State private var releasedBytes = 0
    private let urls = ArtworkRetentionFixture.makeURLs()
    private static let pixels = 540

    private final class WeakImage {
        weak var image: UIImage?
        weak var bitmap: CGImage?
        let bytes: Int

        init(_ image: UIImage) {
            self.image = image
            bitmap = image.cgImage
            bytes = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        }

        var isReleased: Bool { image == nil && bitmap == nil }
    }

    var body: some View {
        NavigationStack {
            VStack {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(64)), count: 3)) {
                    ForEach(urls.dropLast(), id: \.self) { url in
                        artwork(url, label: "Loaded list artwork")
                    }
                }
                Button("Open artwork details") {
                    originalImages = urls.dropLast().compactMap {
                        ArtworkCache.shared.cached($0, pixels: Self.pixels).map(WeakImage.init)
                    }
                    detail = true
                }
            }
            .navigationDestination(isPresented: $detail) {
                VStack {
                    artwork(urls.last!, label: "Loaded detail artwork")
                    Button("Clear decoded cache") {
                        ArtworkCache.shared.discardDecodedImages()
                        Task {
                            for _ in 0..<20 where originalImages.contains(where: { !$0.isReleased }) {
                                try? await Task.sleep(for: .milliseconds(50))
                            }
                            let released = originalImages.filter(\.isReleased)
                            releasedBytes = released.reduce(0) { $0 + $1.bytes }
                            report = "Released \(released.count) of \(originalImages.count) images"
                        }
                    }
                    Text(report)
                    Text(verbatim: String(releasedBytes)).accessibilityIdentifier("releasedArtworkBytes")
                }
            }
        }
    }

    private func artwork(_ url: URL, label: String) -> some View {
        ArtworkLoadingView(url: url, pixels: Self.pixels) { phase in
            if case let .success(image) = phase {
                image.accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityIdentifier(label)
            }
        }
        .frame(width: 64, height: 64)
    }

    private static func makeURLs() -> [URL] {
        let size = CGSize(width: pixels, height: pixels)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let data = image.pngData()
        return (0...12).map { _ in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
            try? data?.write(to: url)
            return url
        }
    }
}

private struct ArtworkRevealFixture: View {
    @State private var side: CGFloat = 0
    private let url: URL = {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
        }
        try? image.pngData()?.write(to: file)
        return file
    }()

    var body: some View {
        VStack {
            SizedArtworkImage(url: url, pixels: 96) { phase in
                if case let .success(image) = phase {
                    image.resizable().overlay { Text("Loaded artwork") }
                }
            }
            .frame(width: side, height: side)

            Button("Reveal artwork") { side = 64 }
        }
    }
}
private struct FixtureRoot: View {
    @State private var shown = false
    @State private var presentation = PlayerPresentation()
    @Namespace private var zoom
    var body: some View {
        Button("Open player") { presentation = PlayerPresentation(); shown = true }
            .padding().background(.blue).matchedTransitionSource(id: "player", in: zoom)
            .fullScreenCover(isPresented: $shown) {
                VStack {
                    Text("Artwork").font(.largeTitle)
                    Text("Controls ready")
                        .modifier(PlayerChromeVisibility(visible: presentation.isVisible))
                        .accessibilityIdentifier("controls")
                    Button("Close") { shown = false }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
                .foregroundStyle(.white)
                .background { PlayerPresentationReader(presentation: presentation) }
                .navigationTransition(.zoom(sourceID: "player", in: zoom))
            }
    }
}
