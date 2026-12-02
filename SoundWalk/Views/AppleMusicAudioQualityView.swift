import MusicKit
import SwiftUI
import UIKit

struct AppleMusicAudioQualityView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var hasAppeared = false

    static let title = "オーディオの品質"

    var body: some View {
        List {
            Section {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Label("iPhoneの設定を開く", systemImage: "gear")
                }
                .accessibilityIdentifier("music.audioQuality.openSettings")
            } footer: {
                if #available(iOS 18.0, *) {
                    Text("設定が開いたら「アプリ」に戻り、「ミュージック」→「オーディオの品質」を開きます。")
                } else {
                    Text("設定の一覧に戻り、「ミュージック」→「オーディオの品質」を開きます。")
                }
            }

            if hasAppeared, scenePhase == .active, model.musicAccessStatus == .authorized {
                ActiveAudioQuality(state: AppleMusicPlayback.shared.state)
            }
        }
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        .settingsPage()
        .onNavigationDidAppear { if !hasAppeared { hasAppeared = true } }
    }
}

private struct ActiveAudioQuality: View {
    @ObservedObject var state: MusicPlayer.State

    var body: some View {
        if let label {
            Section {
                LabeledContent("現在の再生形式", value: label)
            }
        }
    }

    private var label: String? {
        guard state.playbackStatus == .playing || state.playbackStatus == .paused,
              let variant = state.audioVariant else { return nil }
        if variant == .lossyStereo { return "ステレオ" }
        return AudioBadge(variant)?.label
    }
}
