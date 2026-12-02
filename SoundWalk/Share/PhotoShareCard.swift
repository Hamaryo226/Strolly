import SwiftUI
import SoundWalkCore
import AVKit
import CoreTransferable
import PhotosUI

/// 共有する散歩中の写真と、撮ったときに聴いていた曲
struct PhotoShareItem {
    /// 写真の id（`PHAsset.localIdentifier`）
    let photoID: String
    let takenAt: Date
    let song: MusicShareItem?
    let songPositionMs: Int?
    let songDurationMs: Int?
    var isCustom = false

    init(photoID: String, takenAt: Date, song: MusicShareItem?, songPositionMs: Int? = nil, songDurationMs: Int? = nil, isCustom: Bool = false) {
        self.photoID = photoID
        self.takenAt = takenAt
        self.song = song
        self.songPositionMs = songPositionMs
        self.songDurationMs = songDurationMs
        self.isCustom = isCustom
    }

    var shareTitle: String { song.map { "♪ \($0.shareTitle)" } ?? (isCustom ? "写真" : "散歩中に撮った写真") }
}

/// 写真の共有の画像。写真を端まで大きく出し、下の方だけプレイヤーの没入表示と同じく、ぼかした写真へ滑らかに溶かして
/// （境目が帯に見えないよう smootherstep で細かく区切る）、その上に撮ったときに聴いていた曲を載せる。
/// 1行目にアプリの印と撮った日時、2行目にジャケット・曲名・アーティストと、右下に Apple Music のロゴ。
/// 文字とロゴは、写真の下の方が暗ければ白、明るければ黒（暗いときだけ下を少し暗くする）
struct PhotoShareCard: View {
    let item: PhotoShareItem
    let photo: UIImage?
    let artwork: UIImage?
    let tint: Color
    let format: ShareCardFormat
    /// 動画書き出しでは写真のぼかしを一度だけ描き、各フレームで再利用する。
    var renderedBackground: UIImage? = nil
    var brightForeground: Bool? = nil
    var lyric: PhotoVideoLyric? = nil

    /// 写真の下の方が明るいか（文字を黒にする）
    private var isBright: Bool { brightForeground ?? (photo.map { ShareTint.isBright($0, bottom: 0.3) } ?? false) }
    private var foreground: Color { isBright ? .black : .white }

    var body: some View {
        let size = format.size
        let story = format == .story
        ZStack(alignment: .bottomLeading) {
            if let renderedBackground {
                fill(renderedBackground)
            } else {
                background
            }
            VStack(alignment: .leading, spacing: story ? 20 : 14) {
                if let lyric { PhotoVideoLyricView(lyric: lyric, bright: isBright, format: format) }
                info
            }
                .padding(.horizontal, story ? 20 : 16)
                .padding(.bottom, story ? 22 : 14)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .environment(\.colorScheme, isBright ? .light : .dark)
    }

    var background: some View {
        let size = format.size
        let story = format == .story
        return ZStack {
            Color(white: 0.08)
            if let photo {
                fill(photo)
                // ぼかした写真を、下ほど濃く重ねる（透明なフェード。写真が広く見えるよう下の方だけ）
                fill(photo)
                    .blur(radius: 22, opaque: true)
                    .mask { Self.fade(from: story ? 0.13 : 0.2, to: story ? 0.3 : 0.44) }
            } else {
                ShareArtworkPlaceholder(tint: tint, symbol: "photo", side: max(size.width, size.height))
                    .frame(width: size.width, height: size.height)
            }
            // 文字が読めるよう、下ほど少し暗く（明るい写真は少し明るく）する（ここも同じ曲線で）
            (isBright ? Color.white.opacity(0.2) : Color.black.opacity(0.4))
                .mask { Self.fade(from: 0.0, to: story ? 0.28 : 0.42) }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func fill(_ image: UIImage) -> some View {
        let size = format.size
        return Image(uiImage: image).resizable().scaledToFill()
            .frame(width: size.width, height: size.height)
            .clipped()
    }

    /// 下の端（bottom = 0）から上へ、from までは不透明、to で透明になる帯（下からの高さの割合）
    static func fade(from: CGFloat, to: CGFloat, steps: Int = 32) -> some View {
        let stops = (0...steps).map { k -> Gradient.Stop in
            let t = Double(k) / Double(steps)
            let eased = t * t * t * (t * (t * 6 - 15) + 10)
            return Gradient.Stop(color: .black.opacity(1 - eased), location: from + (to - from) * t)
        }
        return LinearGradient(stops: [Gradient.Stop(color: .black, location: 0)] + stops,
                              startPoint: .bottom, endPoint: .top)
    }

    private var info: some View {
        let story = format == .story
        return VStack(alignment: .leading, spacing: story ? 10 : 8) {
            HStack(spacing: 6) {
                // アプリの印（四角い板のない、ルートと印だけのもの。文字と同じ色）
                FootnoteLogo(style: .glyph, size: story ? 17 : 15)
                    .foregroundStyle(foreground)
                Text(item.isCustom ? "SoundWalk" : item.takenAt.formatted(.dateTime.month().day().hour().minute()))
                    .font(.system(size: story ? 11 : 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(foreground.opacity(0.75))
                    .lineLimit(1)
            }
            if let song = item.song {
                HStack(spacing: 11) {
                    cover(side: story ? 50 : 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title)
                            .font(.system(size: story ? 17 : 15, weight: .bold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                        if let artist = song.subtitle {
                            Text(artist)
                                .font(.system(size: story ? 13 : 11, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundStyle(foreground.opacity(0.72))
                        }
                    }
                    .foregroundStyle(foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    // Apple Music のロゴは右下（アーティスト名の高さにそろえる）
                    if song.url != nil {
                        AppleMusicWordmark(size: story ? 12 : 11)
                            .foregroundStyle(foreground)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .padding(.bottom, 2)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func cover(side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.12, style: .continuous)
        return Group {
            if let artwork {
                Image(uiImage: artwork).resizable().scaledToFill().frame(width: side, height: side)
            } else {
                ShareArtworkPlaceholder(tint: tint, side: side)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.15), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

/// 写真の共有の前に、画像を確かめる画面。形（ストーリーズ・正方形）を選び、画像と曲のリンクを一緒に送る
struct PhotoShareView: View {
    let item: PhotoShareItem
    let onClose: () -> Void
    /// 写真を外から渡すとき（見本）。なければ写真ライブラリから読む
    var preloaded: UIImage? = nil
    #if DEBUG
    var videoDemo = false
    #endif

    @State private var format = ShareCardFormat.story
    @State private var photo: UIImage?
    @State private var artwork: UIImage?
    @State private var tint: Color = .gray
    @State private var loaded = false
    @State private var renderedPreview: (request: PreviewRequest, image: UIImage)?
    @State private var previewRevision = 0
    @State private var imageShareRequest: PreviewContent?
    @State private var brightForeground = false
    @State private var isVideo = false
    @State private var video = PhotoVideoShare()
    @State private var selectedItem: PhotoShareItem?
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var loadingPhoto = false
    @State private var photoError: String?
    @State private var choosingSong = false
    @State private var songRevision = 0
    @State private var hasLoadedPhoto = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    private var shareItem: PhotoShareItem { selectedItem ?? item }

    private struct PreviewContent: Equatable {
        let revision: Int
        let format: ShareCardFormat
        let isVideo: Bool
    }

    private struct PreviewRequest: Equatable {
        let content: PreviewContent
        let scale: CGFloat
    }

    private var previewContent: PreviewContent? {
        guard loaded, photo != nil, !isVideo || video.player == nil else { return nil }
        return PreviewContent(revision: previewRevision, format: format, isVideo: isVideo)
    }

    private var previewImage: UIImage? {
        guard let previewContent, renderedPreview?.request.content == previewContent else { return nil }
        return renderedPreview?.image
    }

    @MainActor
    static func present(_ item: PhotoShareItem, photo: UIImage? = nil) {
        ShareSheetPresenter.present { close in PhotoShareView(item: item, onClose: close, preloaded: photo) }
    }

    @MainActor static func presentComposer() {
        present(PhotoShareItem(photoID: "", takenAt: Date(), song: nil, isCustom: true))
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: isVideo ? 12 : 20) {
                        Picker("共有するもの", selection: $isVideo) {
                            Label("写真", systemImage: "photo").tag(false)
                            Label("動画", systemImage: "video").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 20)
                        .disabled(video.exporting)
                        .accessibilityIdentifier("share.media")
                        if loaded, photo == nil, shareItem.photoID.isEmpty {
                            ContentUnavailableView("好きな写真と、好きな曲を", systemImage: "photo.on.rectangle", description: Text("下のボタンから写真と楽曲を選んでください。"))
                                .frame(height: min(geometry.size.height * 0.32, 220))
                        } else if loaded, photo == nil {
                            ContentUnavailableView {
                                Label("写真を読み込めませんでした", systemImage: "photo.badge.exclamationmark")
                            } description: {
                                Text("写真へのアクセスや、元の写真を確認してください。")
                            } actions: {
                                Button("再読み込み") { hasLoadedPhoto = false; Task { await load() } }.buttonStyle(.bordered)
                            }
                        } else {
                            SharePreviewStage(format: format, height: min(geometry.size.height * (isVideo ? 0.36 : 0.52), isVideo ? 270 : 350)) { size in
                                let request = previewRequest(for: size)
                                preview.task(id: request) { renderPreview(request) }
                            }
                        }
                        VStack(spacing: 12) {
                            selections
                            if let photoError { Text(photoError).font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
                            if isVideo, video.output == nil {
                                PhotoVideoPreviewControls(video: video, item: shareItem)
                                    .disabled(loadingPhoto || !loaded || video.importingAudio)
                            }
                            if !isVideo {
                                ShareEditorSection(title: "レイアウト") { ShareFormatPicker(format: $format) }
                            }
                            if isVideo {
                                if video.output != nil {
                                    Label("動画の準備ができました", systemImage: "checkmark.circle.fill")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.green)
                                        .accessibilityIdentifier("photo.video.ready")
                                }
                                PhotoVideoOptions(video: video, item: shareItem, format: $format)
                                if video.output != nil, video.audioURL == nil, let song = shareItem.song {
                                    PhotoVideoInstagramHelp(song: song, start: video.startSeconds)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaInset(edge: .bottom) {
                if isVideo {
                    PhotoVideoActions(video: video, item: shareItem, photo: photo, artwork: artwork, tint: tint, format: format)
                        .disabled(loadingPhoto || !loaded || video.importingAudio)
                } else {
                    ShareEditorFooter {
                        Button {
                            imageShareRequest = previewContent
                        } label: {
                            SharePrimaryLabel(title: imageShareRequest == nil ? "写真を共有" : "画像を準備中…")
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .disabled(previewImage == nil || loadingPhoto || imageShareRequest != nil)
                        .accessibilityIdentifier("share.image.send")
                        Text(shareItem.song?.url == nil ? "写真を画像として共有します" : "曲の情報とApple Musicのリンクを添えて")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("写真と音楽を共有")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる", systemImage: "xmark", action: onClose)
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .tint(Color.secondary)
                        .accessibilityIdentifier("share.close")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完了") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                }
            }
        }
        .tint(.pink)
        .task(id: songRevision) { await load() }
        .task(id: imageShareRequest) { if let imageShareRequest { shareImage(imageShareRequest) } }
        .task(id: "\(isVideo)-\(songRevision)") { if isVideo { await video.prepare(shareItem) } }
        .task(id: selectedPhoto) { if let selectedPhoto { await loadSelectedPhoto(selectedPhoto) } }
        .sheet(isPresented: $choosingSong) {
            ShareSongPicker { song, duration in
                let previous = shareItem
                selectedItem = PhotoShareItem(photoID: previous.photoID, takenAt: previous.takenAt, song: song,
                                              songDurationMs: duration, isCustom: true)
                video.stop()
                video = PhotoVideoShare()
                renderedPreview = nil
                artwork = nil
                loaded = false
                songRevision += 1
                choosingSong = false
            }
        }
        .onChange(of: format) { video.invalidate() }
        .onChange(of: video.configuration) { video.invalidate() }
        .onChange(of: isVideo) {
            if !isVideo { video.player?.pause(); video.preview.stop() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { video.preview.stop(); video.player?.pause() }
            if phase == .background { video.cancel() }
        }
        .onDisappear { video.stop() }
        .interactiveDismissDisabled(video.exporting)
        .alert("動画の共有", isPresented: Binding(get: { video.error != nil }, set: { if !$0 { video.error = nil } })) {
            Button("閉じる", role: .cancel) { video.error = nil }
        } message: { Text(video.error ?? "") }
        .alert("楽曲の試聴", isPresented: Binding(get: { video.preview.error != nil }, set: { if !$0 { video.preview.error = nil } })) {
            Button("閉じる", role: .cancel) { video.preview.error = nil }
        } message: { Text(video.preview.error ?? "") }
    }

    @ViewBuilder private var preview: some View {
        if isVideo, let player = video.player {
            VideoPlayer(player: player)
                .aspectRatio(format.size.width / format.size.height, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .accessibilityLabel("書き出した動画のプレビュー")
                .accessibilityIdentifier("photo.video.exportedPreview")
        } else if isVideo, let previewImage {
            PhotoVideoPreviewCard(video: video, item: shareItem, artwork: artwork, tint: tint,
                                  format: format, background: previewImage, bright: brightForeground)
        } else {
            ShareCardPreviewImage(image: previewImage, format: format)
        }
    }

    private func load() async {
        loaded = false
        // ストーリーズの縦 1920px が埋まる大きさで読む
        let current = shareItem
        let cover = await ShareArtworkLoader.image(current.song?.artworkURL, trackID: current.song?.trackID, pixels: 360)
        guard !Task.isCancelled else { return }
        artwork = cover
        if !hasLoadedPhoto {
            let initialPhoto: UIImage?
            if let preloaded {
                initialPhoto = preloaded
            } else if !current.photoID.isEmpty {
                initialPhoto = await WalkPhotos.image(id: current.photoID, targetSize: CGSize(width: 1920, height: 1920), contentMode: .aspectFill)
            } else {
                initialPhoto = nil
            }
            guard !Task.isCancelled else { return }
            if !hasLoadedPhoto {
                setPhoto(initialPhoto)
                hasLoadedPhoto = true
            }
        }
        tint = ShareTint.color(of: artwork, fallbackKey: current.song?.title ?? current.photoID)
        previewRevision &+= 1
        loaded = true
        #if DEBUG
        if videoDemo, songRevision == 0 {
            let demoFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("PhotoVideoDemo")
            video.useDemo(lines: PhotoVideoShareDemo.lines, motion: PhotoVideoShareDemo.motion,
                          audio: try? PhotoVideoShareDemo.audio(in: demoFolder))
            if ShareEditorDemo.isEnabled { video.durationSeconds = 5 }
            isVideo = true
        }
        #endif
    }

    private func setPhoto(_ image: UIImage?) {
        guard photo !== image else { return }
        photo = image
        brightForeground = image.map { ShareTint.isBright($0, bottom: 0.3) } ?? false
        renderedPreview = nil
    }

    private func makeCard(format: ShareCardFormat) -> PhotoShareCard {
        PhotoShareCard(item: shareItem, photo: photo, artwork: artwork, tint: tint,
                       format: format, brightForeground: brightForeground)
    }

    private func previewRequest(for size: CGSize) -> PreviewRequest? {
        guard let previewContent,
              let scale = ShareCardRenderer.previewScale(fitting: size, format: previewContent.format, displayScale: displayScale) else { return nil }
        return PreviewRequest(content: previewContent, scale: scale)
    }

    private func renderPreview(_ request: PreviewRequest?) {
        guard !Task.isCancelled else { return }
        guard let request, request.content == previewContent else {
            if previewContent == nil { renderedPreview = nil }
            return
        }
        guard renderedPreview?.request != request else { return }
        let format = request.content.format
        let card = makeCard(format: format)
        let image: UIImage?
        if request.content.isVideo {
            image = ShareCardRenderer.image(card.background, format: format, scale: request.scale)
        } else {
            image = ShareCardRenderer.image(card, format: format, scale: request.scale)
        }
        if let image { renderedPreview = (request, image) }
        #if DEBUG
        profileRaster(image, purpose: request.content.isVideo ? "videoPreview" : "photoPreview")
        #endif
    }

    private func shareImage(_ request: PreviewContent) {
        defer { if imageShareRequest == request { imageShareRequest = nil } }
        guard !Task.isCancelled, request == previewContent, !request.isVideo, !loadingPhoto else { return }
        let image: UIImage?
        if let renderedPreview, renderedPreview.request.content == request,
           renderedPreview.request.scale == ShareCardRenderer.exportScale {
            image = renderedPreview.image
        } else {
            image = ShareCardRenderer.image(makeCard(format: request.format), format: request.format)
        }
        guard !Task.isCancelled else { return }
        guard let image else {
            TopBanner.shared.error("共有する写真を準備できませんでした")
            return
        }
        #if DEBUG
        profileRaster(image, purpose: "photoExport")
        #endif
        ActivityShare.present(image: image, title: shareItem.shareTitle, url: shareItem.song?.url)
    }

    #if DEBUG
    private static let profilesRasters = ProcessInfo.processInfo.arguments.contains("--profile-photo-share")

    private func profileRaster(_ image: UIImage?, purpose: String) {
        guard Self.profilesRasters, let image = image?.cgImage else { return }
        AppEventLog.record("photoShareRaster", "purpose=\(purpose) width=\(image.width) height=\(image.height) bytes=\(image.bytesPerRow * image.height)")
    }
    #endif

    private var selections: some View {
        VStack(spacing: 0) {
            PhotosPicker(selection: $selectedPhoto, matching: .images, preferredItemEncoding: .current) {
                selectionRow(title: photo == nil ? "写真を選ぶ" : "写真を変更", subtitle: loadingPhoto ? "読み込み中…" : "写真ライブラリから", symbol: "photo", thumbnail: photo)
                    .overlay(alignment: .trailing) { if loadingPhoto { ProgressView().padding(.trailing, 36) } }
            }
            .accessibilityIdentifier("share.photo.choose")
            Divider().padding(.leading, 62)
            Button { choosingSong = true; video.preview.stop(); video.player?.pause() } label: {
                selectionRow(title: shareItem.song?.title ?? "楽曲を選ぶ", subtitle: shareItem.song?.subtitle ?? "曲名・アーティスト名で検索", symbol: "music.note", thumbnail: artwork)
            }
            .accessibilityIdentifier("share.song.choose")
        }
        .buttonStyle(.plain)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .disabled(video.exporting || loadingPhoto || !loaded)
    }

    private func selectionRow(title: String, subtitle: String, symbol: String, thumbnail: UIImage?) -> some View {
        HStack(spacing: 12) {
            Group {
                if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() }
                else { Image(systemName: symbol).foregroundStyle(.pink).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.pink.opacity(0.08)) }
            }
            .frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(12).contentShape(Rectangle())
    }

    private func loadSelectedPhoto(_ selection: PhotosPickerItem) async {
        loadingPhoto = true
        photoError = nil
        video.preview.stop()
        video.player?.pause()
        defer { if selectedPhoto == selection { loadingPhoto = false } }
        do {
            guard let imported = try await selection.loadTransferable(type: SharePhotoImport.self) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard !Task.isCancelled, selectedPhoto == selection else { return }
            let previous = shareItem
            selectedItem = PhotoShareItem(photoID: selection.itemIdentifier ?? UUID().uuidString, takenAt: Date(), song: previous.song,
                                          songPositionMs: previous.songPositionMs, songDurationMs: previous.songDurationMs, isCustom: true)
            setPhoto(imported.image)
            hasLoadedPhoto = true
            previewRevision &+= 1
            video.invalidate()
        } catch {
            guard !Task.isCancelled, selectedPhoto == selection else { return }
            photoError = "写真を読み込めませんでした。別の写真を選ぶか、もう一度お試しください。"
            selectedPhoto = nil
            loadingPhoto = false
        }
    }
}

private struct SharePhotoImport: Transferable {
    let image: UIImage

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            try decode { ArtworkCache.downsample(file: file.file, pixels: 1920) }
        }
        DataRepresentation(importedContentType: .image) { data in
            try decode { ArtworkCache.downsample(data, pixels: 1920) }
        }
    }

    private static func decode(_ load: () -> UIImage?) throws -> Self {
        try Task.checkCancellation()
        guard let image = load() else { throw CocoaError(.fileReadCorruptFile) }
        try Task.checkCancellation()
        return Self(image: image)
    }
}
