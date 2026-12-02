import LinkPresentation
import UIKit

/// 共有シートの見出しにはサムネイルを使い、共有先には書き出した画像を渡す。
final class ShareImageSource: NSObject, UIActivityItemSource {
    private let image: UIImage
    private let title: String
    private let url: URL?

    private lazy var thumbnail = makeThumbnail()
    private lazy var thumbnailProvider = NSItemProvider(object: thumbnail)

    init(image: UIImage, title: String, url: URL?) {
        self.image = image
        self.title = title
        self.url = url
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { thumbnail }

    func activityViewController(_ controller: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        image
    }

    func activityViewController(_ controller: UIActivityViewController, subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
        title
    }

    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = title
        metadata.originalURL = url
        metadata.imageProvider = thumbnailProvider
        metadata.iconProvider = thumbnailProvider
        return metadata
    }

    private func makeThumbnail() -> UIImage {
        guard let bitmap = image.cgImage else { return image }
        let longestSide = max(bitmap.width, bitmap.height)
        guard longestSide > 512 else { return image }
        let scale = 512 / CGFloat(longestSide)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return image.preparingThumbnail(of: size) ?? image
    }
}
