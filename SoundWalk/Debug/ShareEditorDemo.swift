#if DEBUG
import SwiftUI

/// 共有エディタを実際の画面で検証する入口。素材は Documents/ShareEditorDemo に任意で置く。
@MainActor
enum ShareEditorDemo {
    nonisolated static var mode: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--share-editor-demo"), index + 1 < args.count else { return nil }
        return args[index + 1]
    }
    nonisolated static var isEnabled: Bool { mode != nil }

    static func run() async {
        guard let mode else { return }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("ShareEditorDemo", isDirectory: true)
        let artwork = folder.appendingPathComponent("artwork.jpg")
        var song = ShareCardDemo.song
        if FileManager.default.fileExists(atPath: artwork.path) {
            song = .song(id: "1752992582", title: "LAZY", artist: "a子", album: "GENE", artworkURL: artwork)
        }
        if ProcessInfo.processInfo.arguments.contains("--share-editor-demo-long") { song = ShareCardDemo.longSong }
        if mode == "music" {
            MusicShareView.present(song)
        } else {
            let missingPhoto = ProcessInfo.processInfo.arguments.contains("--share-editor-demo-missing-photo")
            let photo = missingPhoto ? nil : UIImage(contentsOfFile: folder.appendingPathComponent("photo.jpg").path) ?? PhotoVideoShareDemo.photo
            let item = mode == "video" ? PhotoVideoShareDemo.item : PhotoShareItem(photoID: "share-editor-demo", takenAt: Date(timeIntervalSince1970: 1_793_154_600), song: song, songPositionMs: 26_000, songDurationMs: 210_000)
            let audioFolder = documents.appendingPathComponent("PhotoVideoDemo", isDirectory: true)
            try? FileManager.default.createDirectory(at: audioFolder, withIntermediateDirectories: true)
            ShareSheetPresenter.present { close in
                PhotoShareView(item: item, onClose: close, preloaded: photo, videoDemo: mode == "video")
            }
        }
    }
}
#endif
