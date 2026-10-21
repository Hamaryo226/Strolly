import SwiftUI

/// Liquid Glass（iOS 26+）。それより前は従来の素材で代用する
extension View {
    /// 地図の上に浮かべるカード
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat, tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(tint.map { Glass.regular.tint($0.opacity(0.35)) } ?? .regular,
                        in: .rect(cornerRadius: cornerRadius))
        } else {
            background(tint.map { AnyShapeStyle($0.opacity(0.15)) } ?? AnyShapeStyle(.regularMaterial),
                       in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }

    /// 丸いガラス（戻るボタン・小さな記号）
    @ViewBuilder
    func glassCircle() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: .circle)
        } else {
            background(.regularMaterial, in: Circle())
        }
    }

    /// 目立たせるボタン
    @ViewBuilder
    func glassProminentButton() -> some View {
        if #available(iOS 26.0, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }

    /// 控えめなボタン
    @ViewBuilder
    func glassButton() -> some View {
        if #available(iOS 26.0, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }
}
