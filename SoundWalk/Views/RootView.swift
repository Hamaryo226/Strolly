import SoundWalkCore
import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("onboardingCompleted") private var onboardingCompleted = false

    var body: some View {
        NavigationStack {
            if onboardingCompleted {
                main
            } else {
                OnboardingView()
            }
        }
        .task { await model.refreshAccount() }
    }

    /// イントロを終えた後。ログインが切れた場合などはここで個別の画面を出す
    private var main: some View {
        Group {
            switch model.account {
            case .checking:
                ProgressView()
            case .needsClientID:
                ClientIDSetupView()
            case .loggedOut:
                LoginView()
            case .notPremium:
                NotPremiumView()
            case .ready:
                MapScreen()
                    .toolbarBackground(.visible, for: .navigationBar)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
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
                .buttonStyle(.borderedProminent)
            if let error = model.authError {
                Text(error).font(.footnote).foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Button("Client IDを入れ直す") { Task { await model.changeClientID() } }
                .font(.footnote)
        }
        .padding()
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
