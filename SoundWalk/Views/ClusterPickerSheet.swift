import SwiftUI

/// 重なった吹き出しをタップしたときの一覧。再生した順に左から右へジャケットを並べ、自由に横スクロールできる。
/// 下の点（4曲で1つ）をタップ・長押ししてなぞると、その4曲がきれいに並ぶ位置までスクロールする。
/// ジャケットをタップすると、その曲の詳細に切り替わる
struct ClusterPickerSheet: View {
    /// 再生した順（古い順）
    let overlays: [PlayOverlay]
    let onSelect: (UUID) -> Void

    static let perPage = 4
    private let horizontalPadding: CGFloat = 20
    private let spacing: CGFloat = 12

    /// いちばん左に見えている曲
    @State private var leadingID: UUID?
    @State private var width: CGFloat = 0

    private var pageCount: Int { (overlays.count + Self.perPage - 1) / Self.perPage }

    private var itemWidth: CGFloat {
        max(0, (width - horizontalPadding * 2 - spacing * CGFloat(Self.perPage - 1)) / CGFloat(Self.perPage))
    }

    /// 左端の曲から、いま見ているページ（4曲のまとまり）
    private var currentPage: Int {
        let index = leadingID.flatMap { id in overlays.firstIndex { $0.id == id } } ?? 0
        let lastStart = max(0, overlays.count - Self.perPage)
        // 最後まで送ったときは最後のページ
        if index >= lastStart && lastStart > 0 { return pageCount - 1 }
        return min(Int((Double(index) / Double(Self.perPage)).rounded()), pageCount - 1)
    }

    /// そのページの4曲がきれいに並ぶよう左端に来る曲。最後のページは端まで送って4曲並べる
    private func scroll(toPage page: Int) {
        guard !overlays.isEmpty else { return }
        let index = min(page * Self.perPage, max(0, overlays.count - Self.perPage))
        withAnimation(.smooth) { leadingID = overlays[index].id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text("\(overlays.count)曲")
                AppleMusicMark(style: .inline)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, horizontalPadding)

            VStack(spacing: 8) {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: spacing) {
                        ForEach(overlays) { item($0) }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
                .scrollPosition(id: $leadingID, anchor: .leading)
                .scrollIndicators(.hidden)

                PageDots(count: pageCount, current: Binding(get: { currentPage }, set: { scroll(toPage: $0) }))
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 16)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func item(_ overlay: PlayOverlay) -> some View {
        Button { onSelect(overlay.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Artwork(url: overlay.artworkURL, size: itemWidth, placeholderTint: overlay.color)
                Text(overlay.title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text(TimeText.clock(overlay.startedAt))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(width: itemWidth, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(overlay.title) — \(overlay.artist)")
    }
}
