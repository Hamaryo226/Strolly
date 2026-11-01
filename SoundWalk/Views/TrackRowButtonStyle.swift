import SwiftUI

/// 曲の一覧の行を押したときの光り方（ミュージックアプリと同じ）。押した瞬間に行の幅いっぱいが薄く明るくなり、
/// 離すとゆっくり消える。行の左右の余白（List の行の inset）の所まで光らせるので、その幅を渡す
struct TrackRowButtonStyle: ButtonStyle {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Color.white.opacity(configuration.isPressed ? 0.1 : 0)
                    .padding(.leading, -leading)
                    .padding(.trailing, -trailing)
                    // 押したときはすぐ、離したときはゆっくり
                    .animation(configuration.isPressed ? nil : .easeOut(duration: 0.4), value: configuration.isPressed)
            }
    }
}
