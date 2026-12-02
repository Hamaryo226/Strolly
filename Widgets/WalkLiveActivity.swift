import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// 曲を聴きながら歩いている間のライブアクティビティ（`WalkActivityAttributes`）。
/// - ロック画面: ジャケット・曲名・今日の曲数と距離・再生と一時停止のボタン
/// - Dynamic Island: 小さいときは左にジャケット・右に今日の距離。広げると曲名と、歩いている時間・ボタン
struct WalkLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WalkActivityAttributes.self) { context in
            WalkLockScreenView(state: context.state, startedAt: context.attributes.startedAt)
                .activityBackgroundTint(Color(red: 0.78, green: 0.20, blue: 0.40).opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    WalkArtwork(state: state, size: 52)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(state.distanceText).font(.headline.monospacedDigit())
                        Text("\(state.todaySongs)曲").font(.caption).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text(state.title ?? "Strolly").font(.subheadline.weight(.semibold)).lineLimit(1)
                        if let artist = state.artist {
                            Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Label {
                            Text(context.attributes.startedAt, style: .timer).monospacedDigit()
                        } icon: {
                            Image(systemName: "figure.walk")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Spacer()
                        PlayPauseButton(isPlaying: state.isPlaying)
                    }
                }
            } compactLeading: {
                WalkArtwork(state: state, size: 22)
            } compactTrailing: {
                Text(state.distanceText).font(.caption.monospacedDigit()).foregroundStyle(.pink)
            } minimal: {
                FootnoteLogo(style: .glyph, size: 18).foregroundStyle(.pink)
            }
            .keylineTint(.pink)
        }
    }
}

private struct WalkLockScreenView: View {
    let state: WalkActivityAttributes.ContentState
    let startedAt: Date

    var body: some View {
        HStack(spacing: 12) {
            WalkArtwork(state: state, size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title ?? "曲を聴きながら歩いています").font(.headline).lineLimit(1)
                if let artist = state.artist {
                    Text(artist).font(.subheadline).opacity(0.85).lineLimit(1)
                }
                Label("今日 \(state.todaySongs)曲・\(state.distanceText)", systemImage: "figure.walk")
                    .font(.caption.weight(.semibold))
                    .opacity(0.9)
            }
            Spacer(minLength: 0)
            PlayPauseButton(isPlaying: state.isPlaying)
        }
        .foregroundStyle(.white)
        .padding(14)
    }
}

/// アプリの中のプレイヤーの再生・一時停止（ホーム画面のウィジェットと同じ意図）
private struct PlayPauseButton: View {
    let isPlaying: Bool

    var body: some View {
        Button(intent: ToggleInAppPlaybackIntent()) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.title3)
                .frame(width: 40, height: 40)
                .background(.white.opacity(0.22), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPlaying ? "一時停止" : "再生")
    }
}

/// 共有フォルダにある、この曲のジャケット。
private struct WalkArtwork: View {
    let state: WalkActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        let file = state.artworkFile ?? (state.artworkVersion > 0 ? "artwork.jpg" : nil)
        Group {
            if let file, let url = WidgetData.folder?.appendingPathComponent(file),
               let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.white.opacity(0.2)
                    .overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.8)))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
        .id(file)
    }
}
