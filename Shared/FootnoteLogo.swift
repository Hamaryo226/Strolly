import SwiftUI

/// Footnote のマーク。アプリアイコン「01 Primary」（地図の上の曲線のルートと、真ん中の丸い印）を、大きさに合わせて3段階で出す。
/// 絵は `scripts/draw-app-icon.swift` が同じ決まり（ルートの線・太さ・印の比率・色）から書き出したもの（Shared/Brand.xcassets）。
/// - full: アイコンそのもの（地図の背景あり）。大きく出す所（48pt 以上が目安）
/// - compact: 地図の道を省き、ルートと印だけを色で。小さく出す所（20〜48pt）
/// - glyph: ルートと印だけの1色。文字の色（foregroundStyle）で塗る。文字の横・空の状態・ウィジェット
/// ダークモードでは、full と compact は夜の地図の色の版になる
struct FootnoteLogo: View {
    enum Style {
        case full, compact, glyph
    }

    var style: Style = .compact
    var size: CGFloat = 28

    /// iOS のアイコンと同じ角の丸み（辺に対する比）
    static let cornerRatio: CGFloat = 0.2237

    var body: some View {
        Group {
            switch style {
            case .full, .compact:
                let shape = RoundedRectangle(cornerRadius: size * Self.cornerRatio, style: .continuous)
                Image(style == .full ? "FootnoteMarkFull" : "FootnoteMarkCompact")
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
            case .glyph:
                Image("FootnoteGlyph")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            }
        }
        .accessibilityLabel("Footnote")
    }
}

/// アプリのマーク（ルートと印だけの Glyph）と名前を横に並べたもの。名前は SF Pro。
/// マークはアイコンのルートと同じく、深い青から青緑へのグラデーションで塗る
struct FootnoteLockup: View {
    /// 名前の文字の大きさ（マークはこれに合わせる）
    var size: CGFloat = 17

    /// アイコンのルートの色（深い青 → 青緑）
    static let routeGradient = LinearGradient(colors: [Color(red: 0.0, green: 0.22, blue: 0.99),
                                                       Color(red: 0.04, green: 0.53, blue: 0.98),
                                                       Color(red: 0.06, green: 0.87, blue: 0.90)],
                                              startPoint: .bottomLeading, endPoint: .topTrailing)

    var body: some View {
        HStack(spacing: size * 0.35) {
            FootnoteLogo(style: .glyph, size: size * 1.55)
                .foregroundStyle(Self.routeGradient)
            Text("Footnote")
                .font(.system(size: size, weight: .semibold, design: .default))
                .foregroundStyle(.primary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Footnote")
    }
}
