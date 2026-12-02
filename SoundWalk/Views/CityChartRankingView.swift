import SwiftUI

/// 棚の内容を先に表示し、見えている間だけ現在地に応じた並びを計算する。
struct CityChartRankingView<Content: View>: View {
    let section: MusicHomeSection
    let isActive: Bool
    var checksScrollVisibility = true
    @ViewBuilder var content: (MusicHomeSection) -> Content

    @State private var inViewport = false
    @State private var ranking: (source: MusicHomeSection, result: MusicHomeSection)?

    private var displayed: MusicHomeSection {
        guard let ranking, ranking.source == section else { return section }
        return ranking.result
    }

    var body: some View {
        let request = isActive && (!checksScrollVisibility || inViewport) ? section : nil
        Group {
            if checksScrollVisibility {
                if #available(iOS 18.0, *) {
                    content(displayed).onScrollVisibilityChange(threshold: 0.1) { inViewport = $0 }
                } else {
                    content(displayed)
                        .onAppear { inViewport = true }
                        .onDisappear { inViewport = false }
                }
            } else {
                content(displayed)
            }
        }
        .task(id: request, priority: .utility) {
            guard let request else { return }
            await AppleMusicCatalog.shared.rankCityChart(request) { result in
                guard !Task.isCancelled, displayed != result else { return }
                ranking = (request, result)
            }
        }
    }
}
