import SoundWalkCore
import SwiftData
import SwiftUI

/// 再生履歴（記録対象外も含めた判定結果の一覧）と設定
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("crossfadeSeconds") private var crossfade: Double = 0
    @AppStorage("onboardingCompleted") private var onboardingCompleted = true
    @Query(sort: \TrackPlayRecord.observedAt, order: .reverse) private var plays: [TrackPlayRecord]

    var body: some View {
        List {
            Section {
                Stepper("クロスフェード: \(Int(crossfade))秒", value: $crossfade, in: 0...12)
                    .disabled(model.coordinator.isRecording)
            } header: {
                Text("設定")
            } footer: {
                Text("Spotifyアプリのクロスフェード設定と同じ秒数にしてください。記録中は変更できません。")
            }

            Section {
                Toggle("道に沿って補正", isOn: Binding(
                    get: { model.isRoadMatchingEnabled },
                    set: { model.setRoadMatching($0) }))
            } footer: {
                Text("GPSの揺れでずれたルートを、地図の道に沿うように直します。補正のため、ルートの区切りになる地点の座標をAppleの地図サービスに送ります。オフにするとGPSのままのルートに戻ります。")
            }

            Section {
                if plays.isEmpty {
                    Text("まだ記録がありません").foregroundStyle(.secondary)
                }
                ForEach(plays) { play in
                    PlayRow(play: play)
                }
            } header: {
                HStack {
                    Text("再生履歴")
                    Spacer()
                    SpotifyMark(size: 21)
                }
            }

            Section {
                Button("Client IDを変更") { Task { await model.changeClientID() } }
                    .disabled(model.coordinator.isRecording)
                Button("使い方をもう一度見る") { onboardingCompleted = false }
                    .disabled(model.coordinator.isRecording)
                Button("ログアウト", role: .destructive) { Task { await model.logout() } }
            } header: {
                Text("Spotify")
            } footer: {
                Text("Client IDを変更すると、ログアウトしてから新しい開発者アプリで入り直します。")
            }
        }
        .navigationTitle("履歴")
    }
}

private struct PlayRow: View {
    let play: TrackPlayRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(play.title).font(.body)
            HStack {
                Text(play.artist)
                Spacer()
                Text(statusLabel)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .contextMenu {
            // メタデータからSpotifyの該当の曲へのリンク（ガイドライン）
            if let url = SpotifyBrand.trackURL(trackID: play.trackID) {
                Link(destination: url) { Label("LISTEN ON SPOTIFY", systemImage: "arrow.up.right") }
            }
        }
    }

    private var statusLabel: String {
        switch play.status {
        case .playing: return "再生中"
        case .pending: return "処理待ち"
        case .processed:
            guard let meters = play.distanceMeters else { return "記録済み" }
            return "記録済み・\(TimeText.distance(meters))"
        case .failed: return "処理失敗（\(play.failureReason ?? "不明")）"
        case .discarded:
            switch play.discardReason {
            case .seekedForward?, .seekedBackward?: return "対象外（シーク）"
            case .skipped?: return "対象外（スキップ）"
            case .restarted?: return "対象外（頭出し）"
            case .recordingStopped?: return "対象外（記録終了）"
            case .unverifiableGap?: return "対象外（通信途絶）"
            case .inconsistent?, nil: return "対象外"
            }
        }
    }
}
