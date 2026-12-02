import SwiftUI

/// 共有前の編集画面。書き出すカードそのものの比率を保って、操作も届く大きさに収める。
struct SharePreviewStage<Content: View>: View {
    let format: ShareCardFormat
    let height: CGFloat
    @ViewBuilder var content: (CGSize) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let ratio = format.size.width / format.size.height
            let width = min(geometry.size.width, geometry.size.height * ratio)
            let size = CGSize(width: width, height: width / ratio)
            content(size)
                .frame(width: size.width, height: size.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: height)
        .padding(.horizontal, 24)
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: format)
    }
}

/// 画面上のカードの大きさだけを監視して、プレビュー用の画像を描く。
struct ShareCardImagePreview<Card: View>: View {
    let format: ShareCardFormat
    let selection: ShareCardRenderSelection?
    let source: ShareCardRenderSource
    @Binding var rendered: ShareCardRenderSelection.Image?
    @ViewBuilder var card: (ShareCardRenderSelection) -> Card
    @Environment(\.displayScale) private var displayScale
    @State private var size = CGSize.zero

    private struct Request: Equatable {
        let selection: ShareCardRenderSelection
        let scale: CGFloat
    }

    var body: some View {
        let request = selection.flatMap(previewRequest)
        ShareCardPreviewImage(image: rendered?.selection == selection ? rendered?.image : nil, format: format)
            .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
            .task(id: request) {
                guard !Task.isCancelled, let request,
                      rendered?.selection != request.selection || rendered?.scale != request.scale else { return }
                guard let image = ShareCardRenderer.image(card(request.selection), format: request.selection.format, scale: request.scale),
                      !Task.isCancelled else { return }
                rendered = .init(selection: request.selection, scale: request.scale, image: image)
                #if DEBUG
                ShareCardRenderer.profile(image, source: source, purpose: "preview", selection: request.selection)
                #endif
            }
    }

    private func previewRequest(for selection: ShareCardRenderSelection) -> Request? {
        let card = selection.format.size
        // 形式を切り替えた直後は、直前のカードの寸法が残る。表示枠の比率が揃ってから描く。
        let expectedWidth = size.height * card.width / card.height
        guard abs(size.width - expectedWidth) <= 1 / displayScale,
              let scale = ShareCardRenderer.previewScale(fitting: size, format: selection.format, displayScale: displayScale)
        else { return nil }
        return Request(selection: selection, scale: scale)
    }
}

/// 選択中のカードを、共有が押された時点で書き出しサイズに描く。
struct ShareCardExportButton<Card: View, ButtonLabel: View>: View {
    let selection: ShareCardRenderSelection?
    let rendered: ShareCardRenderSelection.Image?
    let source: ShareCardRenderSource
    let title: String
    var url: URL? = nil
    @ViewBuilder var card: (ShareCardRenderSelection) -> Card
    @ViewBuilder var label: (Bool) -> ButtonLabel
    @State private var request: ShareCardRenderSelection?

    var body: some View {
        Button { request = selection } label: { label(request != nil) }
            .disabled(selection == nil || rendered?.selection != selection || request != nil)
            .task(id: request) { if let request { share(request) } }
    }

    private func share(_ selection: ShareCardRenderSelection) {
        defer { if request == selection { request = nil } }
        guard !Task.isCancelled, self.selection == selection else { return }
        let image: UIImage?
        if let rendered, rendered.selection == selection, rendered.scale == ShareCardRenderer.exportScale {
            image = rendered.image
        } else {
            image = ShareCardRenderer.image(card(selection), format: selection.format)
        }
        guard !Task.isCancelled else { return }
        guard let image else {
            TopBanner.shared.error("共有する画像を準備できませんでした")
            return
        }
        #if DEBUG
        ShareCardRenderer.profile(image, source: source, purpose: "export", selection: selection)
        #endif
        ActivityShare.present(image: image, title: title, url: url)
    }
}

struct ShareEditorSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ShareFormatPicker: View {
    @Binding var format: ShareCardFormat

    var body: some View {
        HStack(spacing: 10) {
            ForEach(ShareCardFormat.allCases) { option in
                Button { format = option } label: {
                    HStack(spacing: 10) {
                        Image(systemName: option == .story ? "rectangle.portrait" : "square")
                            .font(.title3.weight(.medium))
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option == .story ? "縦長" : "正方形")
                                .font(.subheadline.weight(.semibold))
                            Text(option == .story ? "9:16" : "1:1")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: format == option ? "checkmark.circle.fill" : "circle")
                            .font(.subheadline)
                            .foregroundStyle(format == option ? Color.pink : Color.secondary.opacity(0.35))
                    }
                    .foregroundStyle(.primary)
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(format == option ? Color.pink : Color.primary.opacity(0.06), lineWidth: format == option ? 1.5 : 1)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option == .story ? "縦長、9対16" : "正方形、1対1")
                .accessibilityAddTraits(format == option ? .isSelected : [])
                .accessibilityIdentifier("share.format.\(option.rawValue)")
            }
        }
    }
}

struct ShareStylePicker: View {
    @Binding var style: ShareCardStyle
    let tint: Color

    var body: some View {
        HStack(spacing: 10) {
            ForEach(ShareCardStyle.allCases) { option in
                Button { style = option } label: {
                    VStack(spacing: 8) {
                        swatch(option)
                            .frame(height: 30)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay {
                                Image(systemName: "music.note")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(option.foreground.opacity(0.8))
                            }
                        Text(option.label).font(.caption.weight(.medium)).foregroundStyle(.primary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(style == option ? Color.pink : Color.primary.opacity(0.06), lineWidth: style == option ? 1.5 : 1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(option.label)の背景")
                .accessibilityAddTraits(style == option ? .isSelected : [])
                .accessibilityIdentifier("share.style.\(option.rawValue)")
            }
        }
    }

    @ViewBuilder private func swatch(_ option: ShareCardStyle) -> some View {
        switch option {
        case .artwork: LinearGradient(colors: [tint, ShareTint.darker(tint, by: 0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .light: Color(white: 0.94)
        case .dark: Color(white: 0.12)
        }
    }
}

struct ShareEditorFooter<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 10, content: content)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .background {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea(edges: .bottom)
                    .overlay(alignment: .top) { Divider().opacity(0.5) }
            }
    }
}

struct SharePrimaryLabel: View {
    let title: String
    var symbol = "square.and.arrow.up"

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 32)
    }
}
