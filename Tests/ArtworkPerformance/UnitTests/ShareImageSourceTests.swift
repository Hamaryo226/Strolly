import LinkPresentation
import UIKit
import XCTest

@MainActor
final class ShareImageSourceTests: XCTestCase {
    func testShareSheetUsesOneThumbnailAndActivitiesReceiveTheFullCard() async throws {
        let url = URL(string: "https://music.apple.com/")!
        let title = "画像とリンクを共有"
        for height in [360, 640] {
            let original = card(width: 360, height: CGFloat(height))
            let source = ShareImageSource(image: original, title: title, url: url)
            let controller = UIActivityViewController(activityItems: [source, url], applicationActivities: nil)
            let placeholder = try XCTUnwrap(source.activityViewControllerPlaceholderItem(controller) as? UIImage)
            let preview = try XCTUnwrap(placeholder.cgImage)
            XCTAssertEqual(preview.height, 512)
            XCTAssertEqual(preview.width, height == 360 ? 512 : 288)
            XCTAssertTrue(source.activityViewController(controller, itemForActivityType: .copyToPasteboard) as? UIImage === original)
            XCTAssertEqual(original.cgImage?.width, 1080)
            XCTAssertEqual(original.cgImage?.height, height * 3)

            let metadata = try XCTUnwrap(source.activityViewControllerLinkMetadata(controller))
            XCTAssertEqual(metadata.title, title)
            XCTAssertEqual(metadata.originalURL, url)
            let provider = try XCTUnwrap(metadata.imageProvider)
            XCTAssertIdentical(metadata.iconProvider, provider)
            let transferred: UIImage = try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadObject(ofClass: UIImage.self) { image, error in
                    if let image = image as? UIImage {
                        continuation.resume(returning: image)
                    } else {
                        continuation.resume(throwing: error ?? CocoaError(.fileReadCorruptFile))
                    }
                }
            }
            XCTAssertEqual(transferred.cgImage?.width, preview.width)
            XCTAssertEqual(transferred.cgImage?.height, preview.height)
        }
    }

    func testSmallImageIsReusedWithoutUpscaling() throws {
        let original = card(width: 64, height: 96)
        let source = ShareImageSource(image: original, title: "共有", url: nil)
        let controller = UIActivityViewController(activityItems: [source], applicationActivities: nil)
        let placeholder = try XCTUnwrap(source.activityViewControllerPlaceholderItem(controller) as? UIImage)
        XCTAssertIdentical(placeholder, original)
    }

    private func card(width: CGFloat, height: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }
}
