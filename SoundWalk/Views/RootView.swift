import SoundWalkCore
import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("onboardingCompleted") private var onboardingCompleted = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Group {
                if onboardingCompleted {
                    main
                } else {
                    OnboardingView()
                        .portraitLocked()
                }
            }
            .transition(.opacity)
        }
        // イントロ→地図、ログイン→地図などの切り替えはクロスフェードで
        .animation(.smooth(duration: 0.35), value: onboardingCompleted)
        .animation(.smooth(duration: 0.35), value: model.account)
        .task { await model.refreshAccount() }
        // 常時記録: 前面に戻ったとき・イントロを終えたとき・許可が変わったときに記録を再開する
        .onChange(of: scenePhase, initial: true) { _, phase in
            // 画面に出ている間は Spotify の再生状態を短い間隔で取る（戻ったときはすぐ取り直す）
            SpotifyPollPacer.shared.setForeground(phase == .active)
            guard phase == .active else { return }
            // 日付が変わってから開いたときは、前の日の足跡を消す
            model.coordinator.refreshTrailIfNewDay()
            // 設定アプリで動きと運動の許可を変えて戻ってきたとき
            model.refreshMotionAuthorization()
            Task {
                await model.resumeRecordingIfNeeded()
                await model.backfillNow()
            }
        }
        .onChange(of: onboardingCompleted) { Task { await model.resumeRecordingIfNeeded() } }
        .onChange(of: model.locationPermission.authorization) {
            Task { await model.resumeRecordingIfNeeded() }
        }
    }

    /// イントロを終えた後。ログインが切れた場合などはここで個別の画面を出す
    private var main: some View {
        Group {
            accountScreen
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var accountScreen: some View {
        switch model.account {
        case .checking:
            ProgressView()
        case .needsClientID:
            ClientIDSetupView()
        case .loggedOut:
            LoginView()
        case .notPremium:
            NotPremiumView()
        case .needsMusicAccess:
            MusicAccessView()
        case .ready:
            MapScreen()
        }
    }
}

private struct LoginView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "map")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("歩いた場所と聴いた曲を地図に残します")
                .multilineTextAlignment(.center)
            Button("Spotifyでログイン") { Task { await model.login() } }
                .glassProminentButton()
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            if let error = model.authError {
                Text(error).font(.footnote).foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Button("Client IDを入れ直す") { Task { await model.changeClientID() } }
                .font(.footnote)
            Button("Apple Musicを使う") { Task { await model.setService(.appleMusic) } }
                .font(.footnote)
        }
        .padding()
        .navigationTitle("SoundWalk")
    }
}

/// Apple Music を使うが、ミュージックへのアクセスが許可されていないとき
private struct MusicAccessView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        ContentUnavailableView {
            Label("ミュージックへのアクセス", systemImage: "music.note")
        } description: {
            Text("「ミュージック」アプリで聴いている曲と再生位置を読むために、アクセスを許可してください。")
        } actions: {
            if model.musicAccessStatus == .notDetermined {
                Button("アクセスを許可") { Task { await model.requestMusicAccess() } }
                    .glassProminentButton()
            } else {
                Button("設定を開く") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .glassProminentButton()
            }
            Button("Spotifyを使う") { Task { await model.setService(.spotify) } }
                .font(.footnote)
        }
        .navigationTitle("SoundWalk")
    }
}

private struct NotPremiumView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("Spotify Premiumが必要です", systemImage: "music.note")
        } description: {
            Text("再生位置の取得にはPremiumプランのアカウントが必要です。")
        } actions: {
            Button("別のアカウントでログイン") { Task { await model.logout() } }
        }
    }
}
