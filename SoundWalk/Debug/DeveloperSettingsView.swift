import StoreKit
import SwiftUI

/// 開発・デバッグ用の設定をまとめたページ（設定の「開発者向け」。デバッグビルドと TestFlight のビルドだけに出す）。
/// 一般に配るビルドで使える項目は設定の画面に、使えない・開発のときだけ使う項目はここに置く。
/// TestFlight のビルドでは、移動ログの書き出し・診断だけ（非公式の歌詞の取得元とデモはデバッグビルドだけ）
struct DeveloperSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(LyricsSettings.key) private var showsLyrics = true
    @AppStorage(LyricsSettings.petitLyricsKey) private var usesPetitLyrics = true
    @State private var madeDemo = false
    @State private var catalogStatus: String?

    var body: some View {
        List {
            #if DEBUG
            Section {
                NavigationLink {
                    ResearchMusicView()
                } label: {
                    SettingLabel("Apple Music研究", symbol: "testtube.2", tint: .indigo)
                }
            }

            Section {
                Toggle(isOn: $usesPetitLyrics) {
                    SettingLabel("プチリリでも探す（非公式）", symbol: "magnifyingglass", tint: .purple)
                }
                .disabled(!showsLyrics)
                Button(role: .destructive) {
                    Task { await LyricsService.shared.clearCache() }
                } label: {
                    SettingLabel("覚えている歌詞を消す", symbol: "trash", tint: .red)
                }
            } header: {
                Text("歌詞")
            } footer: {
                Text("LRCLIBで見つからない曲・行ごとの時刻しかない曲を、プチリリでも探します（文字ごとの時刻まで分かる）。公式アプリが使う窓口を使う非公式の利用で、規約上は認められていない使い方なので、一般に配るビルドでは使いません。一度探した歌詞は端末に残すので、設定を変えたあとは消すと探し直します。")
            }

            Section {
                Button {
                    TopBanner.shared.error("Apple Musicに接続できませんでした。通信の状態を確かめてください")
                } label: {
                    SettingLabel("失敗の知らせを出す", symbol: "exclamationmark.triangle.fill", tint: .red)
                }
                Button {
                    Task {
                        try? await Task.sleep(for: .seconds(3))
                        TopBanner.shared.error("曲を再生できませんでした")
                    }
                } label: {
                    SettingLabel("3秒後に失敗の知らせを出す", symbol: "timer", tint: .orange)
                }
                Button {
                    TopBanner.shared.done("ライブラリに追加しました")
                } label: {
                    SettingLabel("済んだ知らせを出す", symbol: "checkmark.circle.fill", tint: .green)
                }
            } header: {
                Text("上から出る知らせ")
            } footer: {
                Text("3秒後に出すほうは、そのあいだにプレイヤーなどのシートを開いて、シートの上にも出るかを確かめる")
            }
            #endif

            Section {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(AppleMusicCatalog.shared.lastLyricsStatus)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Button("Apple Musicのカタログを確かめる") {
                    catalogStatus = "確かめています…"
                    Task { catalogStatus = await AppleMusicCatalog.shared.checkCatalog() }
                }
                if let catalogStatus {
                    Text(catalogStatus).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Apple Music")
            } footer: {
                Text("上は、最後にApple Musicの歌詞を読んだときの様子。カタログを確かめると、MusicKitが使えるか（App IDでMusicKitがオンか）とメンバーシップの有無が分かります。Apple Musicの歌詞の窓口は、許可のないアプリだと401・403で断られます。そのときはLRCLIBなどで探します。")
            }

            #if DEBUG
            Section {
                Toggle(isOn: Binding(get: { model.isDemoPlayback }, set: { model.setDemoPlayback($0) })) {
                    SettingLabel("疑似再生", symbol: "play.circle", tint: .green)
                }
                Button {
                    model.makeDemoRecords()
                    madeDemo = true
                } label: {
                    SettingLabel("デモの記録を作る", symbol: "plus.circle", tint: .blue)
                }
                Button(role: .destructive) {
                    model.removeDemoRecords()
                } label: {
                    SettingLabel("デモの記録を消す", symbol: "trash", tint: .red)
                }
            } header: {
                Text("デモ")
            } footer: {
                Text("疑似再生は、記録済みの曲（なければ見本の曲）を30秒ずつ順に再生しているふりをします。再生中のバーやプレイヤー（スキップ・お気に入り・次に再生）がそのまま動き、シミュレータで歩く位置を流すと地図にルートが出ます。デモの記録は、今いるあたりに歩いた4曲（1曲は一時停止あり）と立ち止まって聴いた3曲を作ります。")
            }
            .sensoryFeedback(.success, trigger: madeDemo)
            #endif

            Section {
                NavigationLink {
                    MovementLogExportView()
                } label: {
                    SettingLabel("移動ログを書き出す", symbol: "square.and.arrow.up", tint: .teal)
                }
            } header: {
                Text("ログ")
            } footer: {
                Text("日付ごとに、位置・再生の判定・ルート・歩数と動きをJSONファイルに書き出します。不具合を調べるときに送ってください。")
            }

            Section {
                // Dynamic Island に位置情報の表示が出るときに、原因を確かめる
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(model.coordinator.locationDiagnostics)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("位置情報の診断")
            } footer: {
                Text("位置情報の許可・記録の状態・表示付きのセッションの有無。Dynamic Islandに位置情報の表示が出るときの原因を確かめるのに使います。")
            }
        }
        .navigationTitle("開発者向け")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// どう配ったビルドか（開発者向けのページを出すかを決める）
enum BuildChannel {
    static var isDebug: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// TestFlight で配ったビルドか（App Store のサンドボックスの環境で動いている）
    static func isTestFlight() async -> Bool {
        guard let result = try? await AppTransaction.shared else { return false }
        switch result {
        case .verified(let transaction), .unverified(let transaction, _):
            return transaction.environment == .sandbox
        }
    }
}
