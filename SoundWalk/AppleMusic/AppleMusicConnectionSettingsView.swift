import SwiftUI

/// 設定 > Apple Music > 歌詞・動画と認証。保存した値は再表示しない。
struct AppleMusicConnectionSettingsView: View {
    @AppStorage(AppleMusicWebSettings.lyricsKey) private var lyricsEnabled = true
    @AppStorage(AppleMusicWebSettings.motionKey) private var motionEnabled = true
    @AppStorage(AppleMusicWebSettings.storefrontKey) private var storefront = "jp"
    @State private var client = AppleMusicWebClient.shared
    @State private var bearer = ""
    @State private var userToken = ""
    @State private var message: String?

    var body: some View {
        List {
            Section {
                Toggle("Apple Musicの歌詞を取得", isOn: $lyricsEnabled)
                    .accessibilityIdentifier("appleMusic.lyrics")
                Toggle("動画アートワークを使用", isOn: $motionEnabled)
                    .accessibilityIdentifier("appleMusic.motion")
                Picker("地域（自動で取得できないとき）", selection: $storefront) {
                    Text("日本").tag("jp")
                    Text("アメリカ").tag("us")
                    Text("イギリス").tag("gb")
                    if !["jp", "us", "gb"].contains(storefront) { Text(storefront.uppercased()).tag(storefront) }
                }
            } footer: {
                Text("歌詞と動画はApple Musicから取得します。歌詞の表示方法は設定の「歌詞」で変更できます。取得できない曲は歌詞を表示せず、動画がない作品は静止画を使います。")
            }

            Section {
                Text(client.authenticationSummary).font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("appleMusic.authenticationStatus")
                SecureField("media-user-token", text: $userToken)
                    .accessibilityIdentifier("appleMusic.userToken")
                DisclosureGroup("クライアント認証を指定する") {
                    SecureField("Bearer（空欄なら自動取得）", text: $bearer)
                        .accessibilityIdentifier("appleMusic.bearer")
                }
                Button("認証情報を保存") { save() }
                    .disabled(bearer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                              userToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("appleMusic.saveCredentials")
                Button("保存した認証情報を削除", role: .destructive) { delete() }
                    .accessibilityIdentifier("appleMusic.deleteCredentials")
                if let message { Text(message).font(.caption).accessibilityIdentifier("appleMusic.credentialMessage") }
            } header: {
                Text("認証")
            } footer: {
                Text("クライアント認証は自動取得します。media-user-tokenを保存すると、歌詞の取得に組み合わせて使います。保存しない場合はMusicKitの認証を使います。入力した値はこの端末のKeychainに保存し、Appleへの通信だけに使用します。保存済みの値は表示しません。")
            }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .privacySensitive()

            Section {
                LabeledContent("歌詞", value: client.lyricsStatus)
                LabeledContent("動画", value: client.motionStatus)
                Button("接続状態をリセットして再試行") { reset() }
                    .accessibilityIdentifier("appleMusic.retry")
            } header: {
                Text("取得の状態")
            } footer: {
                Text("認証が拒否された場合は、認証情報を更新して再試行してください。保存した認証情報があっても、アカウントの権限や作品によって取得できない場合があります。")
            }
        }
        .navigationTitle("歌詞・動画と認証")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: lyricsEnabled) { reset() }
        .onChange(of: motionEnabled) { reset() }
        .onChange(of: storefront) { reset() }
        .onDisappear { bearer = ""; userToken = "" }
    }

    private func save() {
        do {
            try client.saveCredentials(bearer: bearer, userToken: userToken)
            bearer = ""
            userToken = ""
            message = "この端末に保存しました"
            Task { await LyricsService.shared.clearCache() }
        } catch { message = "保存できませんでした。入力内容と端末の状態を確認してください。" }
    }

    private func delete() {
        do {
            try client.deleteCredentials()
            bearer = ""
            userToken = ""
            message = "保存した認証情報を削除しました"
            Task { await LyricsService.shared.clearCache() }
        } catch { message = "削除できませんでした。端末の状態を確認してください。" }
    }

    private func reset() {
        client.reset()
        Task { await LyricsService.shared.clearCache() }
    }
}
