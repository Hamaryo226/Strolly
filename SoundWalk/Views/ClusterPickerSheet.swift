import SwiftUI

/// まとまりを開いた時点の再生順と曲IDの位置。一覧と曲詳細で共有する。
struct MapClusterItems {
    let memberIDs: [UUID]
    let overlays: [PlayOverlay]
    let indices: [UUID: Int]

    init(memberIDs: [UUID], overlaysByID: [UUID: PlayOverlay]) {
        self.memberIDs = memberIDs
        overlays = memberIDs.reversed().compactMap { overlaysByID[$0] }
            .sorted { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }
        var indices: [UUID: Int] = [:]
        indices.reserveCapacity(overlays.count)
        for (index, overlay) in overlays.enumerated() where indices[overlay.id] == nil {
            indices[overlay.id] = index
        }
        self.indices = indices
    }
}

/// 重なった吹き出しをタップしたときの一覧。再生した順に左から右へジャケットを並べ、自由に横スクロールできる。
/// 下の点（4曲で1つ）をタップ・長押ししてなぞると、その4曲がきれいに並ぶ位置までスクロールする。
/// ジャケットをタップすると、その曲の詳細に切り替わる
struct ClusterPickerSheet: View {
    let items: MapClusterItems
    let measurementWidth: CGFloat?
    let onSelect: (UUID) -> Void

    static let perPage = 4
    private let horizontalPadding: CGFloat = 20
    private let spacing: CGFloat = 12

    /// いちばん左に見えている曲
    @State private var leadingID: UUID?
    @State private var width: CGFloat = 0

    private var overlays: [PlayOverlay] { items.overlays }
    private var pageCount: Int { (overlays.count + Self.perPage - 1) / Self.perPage }

    private var itemWidth: CGFloat {
        let available = measurementWidth ?? width
        return max(0, (available - horizontalPadding * 2 - spacing * CGFloat(Self.perPage - 1)) / CGFloat(Self.perPage))
    }

    /// 左端の曲から、いま見ているページ（4曲のまとまり）
    private var currentPage: Int {
        let index = leadingID.flatMap { items.indices[$0] } ?? 0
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
                if measurementWidth != nil {
                    // 高さはジャケットと2行のラベルで決まる。計測用にスクロールや画像取得を作らない。
                    if let first = overlays.first {
                        itemLabel(first, measuring: true)
                            .padding(.horizontal, horizontalPadding)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: spacing) {
                            ForEach(overlays) { item($0) }
                        }
                        .scrollTargetLayout()
                    }
                    .contentMargins(.horizontal, horizontalPadding, for: .scrollContent)
                    .scrollPosition(id: $leadingID, anchor: .leading)
                    .scrollIndicators(.hidden)
                }

                PageDots(count: pageCount, current: Binding(get: { currentPage }, set: { scroll(toPage: $0) }))
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 16)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured in
            if measurementWidth == nil { width = measured }
        }
    }

    private func item(_ overlay: PlayOverlay) -> some View {
        Button { onSelect(overlay.id) } label: {
            itemLabel(overlay, measuring: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(overlay.title) — \(overlay.artist)")
    }

    private func itemLabel(_ overlay: PlayOverlay, measuring: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if measuring {
                Color.clear.frame(width: itemWidth, height: itemWidth)
            } else {
                Artwork(url: overlay.artworkURL, size: itemWidth, placeholderTint: overlay.color)
            }
            Text(overlay.title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            Text(TimeText.clock(overlay.startedAt))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(width: itemWidth, alignment: .leading)
    }
}
