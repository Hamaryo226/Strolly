import MusicKit
import SwiftUI

/// 音の形式の印（ミュージックアプリと同じく「Dolby Atmos」「ハイレゾロスレス」「ロスレス」）。
/// Apple Music だけが配っている形式で、アルバム・曲が対応しているか（`audioVariants`）と、
/// 今どの形式で鳴っているか（`MusicPlayer.State.audioVariant`）を MusicKit で読める
enum AudioBadge: String, Sendable, Hashable, CaseIterable {
    case dolbyAtmos, spatialAudio, dolbyAudio, hiResLossless, lossless

    var label: String {
        switch self {
        case .dolbyAtmos: return "Dolby Atmos"
        case .spatialAudio: return "空間オーディオ"
        case .dolbyAudio: return "Dolby Audio"
        case .hiResLossless: return "ハイレゾロスレス"
        case .lossless: return "ロスレス"
        }
    }

    /// Dolby の印（二つの D の記号と、細い文字で出す）
    var isDolby: Bool { self == .dolbyAtmos || self == .dolbyAudio }

    var symbol: String {
        switch self {
        case .dolbyAtmos, .spatialAudio, .dolbyAudio: return "spatial.audio"
        case .hiResLossless, .lossless: return "waveform"
        }
    }

    init?(_ variant: AudioVariant) {
        switch variant {
        case .dolbyAtmos: self = .dolbyAtmos
        case .dolbyAudio: self = .dolbyAudio
        case .highResolutionLossless: self = .hiResLossless
        case .lossless: self = .lossless
        case .lossyStereo: return nil
        default:
            if #available(iOS 17.2, *), variant == .spatialAudio { self = .spatialAudio } else { return nil }
        }
    }

    /// 対応している形式から、出す印（ミュージックアプリと同じく、空間オーディオの1つとロスレスの1つまで）
    static func badges(for variants: [AudioVariant]?) -> [AudioBadge] {
        let all = Set((variants ?? []).compactMap(AudioBadge.init))
        let spatial = [AudioBadge.dolbyAtmos, .spatialAudio, .dolbyAudio].first { all.contains($0) }
        let lossless = [AudioBadge.hiResLossless, .lossless].first { all.contains($0) }
        return [spatial, lossless].compactMap { $0 }
    }
}

/// 音の形式の印（小さな角丸の枠に、記号と名前）
struct AudioBadgeLabel: View {
    let badge: AudioBadge
    var opacity: Double = 0.6
    /// ロスレスの記号の高さ（アルバムの画面と同じ記号を、この文字の大きさに合わせる）
    @ScaledMetric(relativeTo: .caption2) private var glyphHeight: CGFloat = 8.5

    var body: some View {
        Label {
            Text(badge.label)
        } icon: {
            switch badge {
            case .lossless, .hiResLossless:
                // SF Symbols にはないので、アルバムの画面と同じ記号を描く（`LosslessGlyph`）
                LosslessGlyph()
                    .stroke(style: StrokeStyle(lineWidth: glyphHeight * 0.1, lineCap: .round, lineJoin: .round))
                    .frame(width: glyphHeight * 1.9, height: glyphHeight)
            case .dolbyAtmos, .dolbyAudio:
                DolbyGlyph()
                    .frame(width: glyphHeight * DolbyGlyph.aspect, height: glyphHeight)
            default:
                Image(systemName: badge.symbol)
            }
        }
        .labelStyle(AudioBadgeLabelStyle())
        .font(.caption2.weight(badge.isDolby ? .regular : .semibold))
        .foregroundStyle(.white.opacity(opacity))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(.white.opacity(opacity * 0.18), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .accessibilityLabel(badge.label)
    }
}

private struct AudioBadgeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// 音の形式の印を、文字の並びの中に記号と名前で出す（ミュージックアプリのアルバムの画面の「· ∿ ロスレス」と同じ。
/// 大きさ・色は周りの文字に合わせる）
struct AudioBadgeInline: View {
    let badge: AudioBadge
    @ScaledMetric(relativeTo: .footnote) private var glyphHeight: CGFloat = 10

    var body: some View {
        HStack(spacing: 3) {
            switch badge {
            case .lossless, .hiResLossless:
                LosslessGlyph()
                    .stroke(style: StrokeStyle(lineWidth: glyphHeight * 0.09, lineCap: .round, lineJoin: .round))
                    .frame(width: glyphHeight * 1.9, height: glyphHeight)
            case .dolbyAtmos, .dolbyAudio:
                DolbyGlyph()
                    .frame(width: glyphHeight * DolbyGlyph.aspect, height: glyphHeight)
            default:
                Image(systemName: badge.symbol).imageScale(.small)
            }
            // 「Dolby Atmos」は、周りの太い文字より細く（ミュージックアプリと同じ）
            Text(badge.label)
                .fontWeight(badge.isDolby ? .regular : nil)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(badge.label)
    }
}

/// ロスレスの記号: 少しずつ右へずらして重ねた、3本の細い波（ミュージックアプリの記号に似せて描く。SF Symbols にはない）
struct LosslessGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let length = rect.width * 0.66
        let amplitude = rect.height * 0.42
        let start = -0.15 * Double.pi, end = 2.25 * Double.pi
        let steps = 40
        for k in 0..<3 {
            let x0 = rect.minX + rect.width * 0.17 * Double(k)
            for i in 0...steps {
                let theta = start + (end - start) * Double(i) / Double(steps)
                let point = CGPoint(x: x0 + length * (theta - start) / (end - start), y: rect.midY - amplitude * sin(theta))
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
        return path
    }
}

/// Dolby の記号（ミュージックアプリの記号に似せて描く。SF Symbols にはない）:
/// 平らな辺を外に向けて背中合わせにした、塗りつぶしの二つの D（左は右に丸く、右は左に丸い）
struct DolbyGlyph: Shape {
    /// 高さに対する幅
    static let aspect: CGFloat = 1.75

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = rect.height / 2
        // 二つの D の間のすき間
        let gap = rect.height * 0.04
        let width = (rect.width - gap) / 2
        let flat = max(width - r, 0)
        // 左の D: 左が平ら、右が半円
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + flat, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.minX + flat, y: rect.midY), radius: r,
                    startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        // 右の D: 右が平ら、左が半円
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - flat, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.maxX - flat, y: rect.midY), radius: r,
                    startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: true)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Apple Digital Master の記号（ミュージックアプリの記号に似せて描く。SF Symbols にはない）: 左を向いた三角と、それを切る線
struct DigitalMasterGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.1))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY + rect.height * 0.18))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.45, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}
