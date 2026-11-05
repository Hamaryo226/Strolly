import SoundWalkCore
import SwiftUI

/// 会話の下に固定する入力欄と再生中の曲。
struct TenkunComposer: View {
    @Binding var draft: String
    var focus: FocusState<Bool>.Binding
    let unavailableReason: String?
    let isResponding: Bool
    let onSend: () -> Void
    let onOpenPlayer: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    private var canSend: Bool {
        !isResponding && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 6) {
            TenkunPlayerChip(track: model.coordinator.nowPlaying?.track, onOpen: onOpenPlayer)
            composer
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
    }

    private var composer: some View {
        Group {
            if let unavailableReason {
                unavailable(unavailableReason)
            } else {
                input
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
        .overlay {
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(.primary.opacity(0.09))
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.16 : 0.06), radius: 12, y: 3)
    }

    private var input: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField("点くんに話しかける", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .focused(focus)
                .submitLabel(.send)
                .onSubmit(onSend)
                .font(.body)
                .padding(.leading, 14)
                .padding(.vertical, 11)
                .accessibilityIdentifier("tenkun.composer.input")

            Button(action: onSend) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(canSend ? Color(uiColor: .systemBackground) : .secondary)
                    .frame(width: 32, height: 32)
                    .background(canSend ? Color.primary : Color(uiColor: .tertiarySystemFill), in: .circle)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("送る")
            .accessibilityIdentifier("tenkun.composer.send")
        }
        .padding(.trailing, 4)
        .padding(.vertical, 2)
    }

    private func unavailable(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("いまはお話しできないみたい")
                .font(.subheadline.weight(.semibold))
            Text(reason)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }
}

/// 入力欄とは別に置く、フルプレイヤーへの入口。
private struct TenkunPlayerChip: View {
    let track: TrackInfo?
    let onOpen: () -> Void
    @Environment(\.tenkunMiniPlayerReturn) private var playerReturn

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 7) {
                Artwork(url: track?.artworkURL, size: 24, cornerRadius: 5)
                    .accessibilityHidden(true)
                Text(track?.title ?? "再生停止中")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .frame(minHeight: 34)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .capsule)
            .overlay { Capsule().strokeBorder(.primary.opacity(0.09)).allowsHitTesting(false) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                if !frame.isEmpty { playerReturn?.source = frame }
            }
            .opacity(playerReturn?.flight == nil ? 1 : 0)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(track.map { "\($0.title)、\($0.artist)" } ?? "再生停止中")
        .accessibilityHint("プレイヤーを開く")
        .accessibilityIdentifier("tenkun.composer.player")
        .modifier(PlayerZoomSource())
        .frame(maxWidth: 216)
    }
}
