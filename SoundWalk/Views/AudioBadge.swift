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
