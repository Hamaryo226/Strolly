#if DEBUG
import SwiftUI

/// 曲が変わったときのガラスの動き（`ArtworkGlassTransition`）を、決まった時点ごとに PNG で書き出す（`--artwork-glass-demo`）。
/// Documents/ArtworkGlass に書く
enum ArtworkGlassDemo {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("--artwork-glass-demo") }

    @MainActor
    static func run() async {
        guard isEnabled else { return }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ArtworkGlass", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let url = ShareCardDemo.song.artworkURL, let cover = await ArtworkCache.shared.image(url, pixels: 1200) else { return }
        let side: CGFloat = 360
        let times = stride(from: 0.10, through: 1.35, by: 0.05)
        for t in times {
            let view = Image(uiImage: cover).resizable().frame(width: side, height: side)
                .artworkGlass(at: t, side: side,
                              previous: LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom))
                .frame(width: side, height: side)
                .clipped()
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let data = renderer.uiImage?.pngData() {
                try? data.write(to: folder.appendingPathComponent(String(format: "g%04d.png", Int((t * 1000).rounded()))))
            }
        }
        print("ArtworkGlassDemo: \(folder.path)")
    }
}
#endif
