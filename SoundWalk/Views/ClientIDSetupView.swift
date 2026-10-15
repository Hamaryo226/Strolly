import SwiftUI
import UIKit

/// 初回設定: 各ユーザーが自分のSpotify開発者アプリを作り、その Client ID を入力する。
/// Development Mode の人数制限（1アプリ5人・許可リスト登録）を避けるため、ユーザーごとに別のアプリを使う。
struct ClientIDSetupView: View {
    /// 保存できたときに呼ぶ（イントロでは次のステップへ進む）
    var onSaved: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var input = SpotifyConfig.clientID
    @State private var copied = false
    @State private var isSaving = false

    var body: some View {
        Form {
            Section {
                Text("SoundWalkは、あなた自身のSpotify開発者アプリを通して再生状態を読み取ります。最初に一度だけ、次の手順で作成してください（5分ほど）。")
                    .font(.subheadline)
            } footer: {
                Text("Spotifyの仕組み上、1つの開発者アプリを使えるのは5人までです。各自が自分のアプリを使うことで、人数の制限がなくなり、SoundWalkが誰かのメールアドレスを預かる必要もなくなります。")
            }

            Section("1. 開発者アプリを作る") {
                Button {
                    openURL(SpotifyConfig.dashboardURL)
                } label: {
                    Label("Spotify Developer Dashboardを開く", systemImage: "safari")
                }
                Text("Spotify Premiumのアカウントでログインし、「Create app」を押します。アプリ名と説明は自由です（例: SoundWalk personal）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Text(SpotifyConfig.redirectURI)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    Spacer()
                    Button(copied ? "コピーしました" : "コピー") {
                        UIPasteboard.general.string = SpotifyConfig.redirectURI
                        copied = true
                    }
                    .buttonStyle(.bordered)
                }
                Text("「Which API/SDKs are you planning to use?」では Web API を選びます。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("2. Redirect URIを登録する")
            } footer: {
                Text("アプリ作成画面の Redirect URIs に、上の値をそのまま追加して保存します。")
            }

            Section {
                HStack {
                    TextField("32桁の英数字", text: $input)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { strings in
                        guard let first = strings.first else { return }
                        Task { @MainActor in input = first }
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                }
                Button {
                    isSaving = true
                    Task {
                        await model.saveClientID(input)
                        isSaving = false
                        if SpotifyConfig.hasClientID && model.authError == nil { onSaved?() }
                    }
                } label: {
                    HStack {
                        Text("保存して次へ")
                        if isSaving { Spacer(); ProgressView() }
                    }
                }
                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || isSaving)
                if let error = model.authError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            } header: {
                Text("3. Client IDを入力する")
            } footer: {
                Text("作成したアプリの Settings 画面に表示されます。Client IDはこの端末にだけ保存され、SoundWalkのサーバーには送られません。開発者アプリは、作成したSpotifyアカウントでログインしたときだけ使えます。")
            }
        }
        .navigationTitle("Spotifyの準備")
    }
}
