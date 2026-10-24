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

    var body: some View {
        Label(badge.label, systemImage: badge.symbol)
            .labelStyle(AudioBadgeLabelStyle())
            .font(.caption2.weight(.semibold))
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
            default:
                Image(systemName: badge.symbol).imageScale(.small)
            }
            Text(badge.label)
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
