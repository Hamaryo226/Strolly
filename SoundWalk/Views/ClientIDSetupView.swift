import SwiftUI
import UIKit

/// 初回設定: 各ユーザーが自分のSpotify開発者アプリを作り、その Client ID を入力する。
/// Development Mode の人数制限（1アプリ5人・許可リスト登録）を避けるため、ユーザーごとに別のアプリを使う。
struct ClientIDSetupView: View {
    /// 保存できたときに呼ぶ（イントロでは次のステップへ進む）
    var onSaved: (() -> Void)?
    /// イントロでは、いちばん上に大きな見出しを出す
    var title: String?

    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var input = SpotifyConfig.clientID
    @State private var copied = false
    @State private var isSaving = false
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            if let title {
                Section {
                    Text(title)
                        .font(.largeTitle.bold())
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
            }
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
                VStack(alignment: .leading, spacing: 10) {
                    TextField("例: 8cc3d0818fef473b9ce9997fc6a1b2c3", text: $input, axis: .vertical)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(1...2)
                        .focused($focused)
                        .onChange(of: input) { model.clearAuthError() }
                    HStack(spacing: 10) {
                        // 入力の状態（何文字か・形が正しいか）をその場で見せる
                        Label(inputStatus.text, systemImage: inputStatus.symbol)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(inputStatus.color)
                            .contentTransition(.numericText())
                        Spacer(minLength: 0)
                        PasteButton(payloadType: String.self) { strings in
                            guard let first = strings.first else { return }
                            Task { @MainActor in input = first.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
                .animation(.snappy(duration: 0.2), value: inputStatus.text)
                if let error = model.authError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
                // イントロでは保存のボタンを画面の下に大きく出す（ほかのページの「次へ」と同じ場所）
                if onSaved == nil {
                    Button { save() } label: {
                        HStack {
                            Text("保存")
                            if isSaving { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!isValid || isSaving)
                }
            } header: {
                Text("3. Client IDを貼り付ける")
            } footer: {
                Text("作成したアプリの「Settings」を開くと「Client ID」（32桁の英数字）が出ます。コピーして、上の「ペースト」で貼り付けてください。Client IDはこの端末にだけ保存され、SoundWalkのサーバーには送られません。")
            }
            // イントロの外（設定から Client ID を入れ直すとき）では、Apple Music に切り替えることもできる
            if onSaved == nil {
                Section {
                    Button("代わりにApple Musicを使う") { Task { await model.setService(.appleMusic) } }
                } footer: {
                    Text("iPhoneの「ミュージック」アプリで聴いている曲を記録します。開発者アプリは要りません。")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if onSaved != nil {
                VStack(spacing: 6) {
                    Button { save() } label: {
                        ZStack {
                            Text(isValid ? "保存して次へ" : "Client IDを貼り付けてください").opacity(isSaving ? 0 : 1)
                            if isSaving { ProgressView().tint(.white) }
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .glassProminentButton()
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .disabled(!isValid || isSaving)
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .background(Color(uiColor: .systemBackground).opacity(0.001))
            }
        }
        .animation(.snappy(duration: 0.25), value: isValid)
        .navigationTitle("Spotifyの準備")
    }

    private var trimmed: String { input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private var isValid: Bool { SpotifyConfig.isValidClientID(trimmed) }

    private var inputStatus: (text: String, symbol: String, color: Color) {
        if trimmed.isEmpty { return ("未入力", "circle.dashed", .secondary) }
        if isValid { return ("形は正しいです", "checkmark.circle.fill", .green) }
        if !trimmed.allSatisfy(\.isHexDigit) { return ("使えない文字があります（0〜9・a〜f）", "exclamationmark.circle.fill", .orange) }
        return ("\(trimmed.count) / 32文字", "exclamationmark.circle.fill", .orange)
    }

    private func save() {
        focused = false
        isSaving = true
        Task {
            let saved = await model.saveClientID(input)
            isSaving = false
            // 呼び出し制限などで確かめられなくても、保存できていれば先へ進む（ログインの所で改めて確かめる）
            if saved { onSaved?() }
        }
    }
}
