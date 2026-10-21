import CoreMotion
import MusicKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// 設定。記録・ルートの補正・歌詞・再生履歴・Spotify のアカウント
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @AppStorage("crossfadeSeconds") private var crossfade: Double = 0
    @AppStorage("onboardingCompleted") private var onboardingCompleted = true
    @AppStorage(LyricsSettings.key) private var showsLyrics = true
    @AppStorage(LyricsSettings.onMapKey) private var showsLyricsOnMap = true
    @AppStorage(LyricsSettings.sweepKey) private var sweepsLyrics = true
    @Query private var plays: [TrackPlayRecord]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            // 再生履歴と、記録できる場面の説明（いちばん使うものを上に）
            Section {
                NavigationLink {
                    PlayHistoryView()
                } label: {
                    SettingLabel("再生履歴", symbol: "clock", tint: .blue) {
                        Text("\(plays.count)件")
                    }
                }
                NavigationLink {
                    RecordingLimitsView()
                } label: {
                    SettingLabel("記録できる場面・できない場面", symbol: "questionmark.circle", tint: .indigo)
                }
            }

            // 曲の再生に使うサービス。切り替えても、記録した曲はそのまま残る
            Section {
                // 2つから選ぶので、並べて一目で分かるようにする
                Picker("音楽サービス", selection: Binding(get: { model.service },
                                                     set: { service in Task { await model.setService(service) } })) {
                    ForEach(MusicService.allCases) { service in
                        Text(service.displayName).tag(service)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("音楽サービス")
            } footer: {
                Text(model.service == .appleMusic
                     ? "アプリの中で再生した曲と、iPhoneの「ミュージック」アプリで聴いている曲を記録します。アルバムやアーティストのページから再生するとアプリの中で鳴り、「次に再生」の一覧も使えます（ミュージックアプリで再生した曲では使えません）。お気に入りは使えず、アプリが止まっていた間の曲は補えません。"
                     : "Spotifyアプリで聴いている曲を記録します（自分の開発者アプリを使います）。")
            }

            if model.service == .spotify {
                Section {
                    if case .ready(let name) = model.account {
                        LabeledContent {
                            Text(name ?? "ログイン中")
                        } label: {
                            SettingLabel("アカウント", symbol: "person.crop.circle", tint: .green)
                        }
                    }
                    Button("Client IDを変更") { Task { await model.changeClientID() } }
                    Button("ログアウト", role: .destructive) { Task { await model.logout() } }
                } header: {
                    Text("Spotify")
                } footer: {
                    Text("Client IDを変更すると、ログアウトしてから新しい開発者アプリで入り直します。")
                }
            } else {
                Section {
                    LabeledContent {
                        Text(model.musicAccessStatus == .authorized ? "許可" : "許可されていません")
                    } label: {
                        SettingLabel("ミュージックへのアクセス", symbol: "music.note.list", tint: .pink)
                    }
                    if model.musicAccessStatus == .notDetermined {
                        Button("アクセスを許可") { Task { await model.requestMusicAccess() } }
                    } else if model.musicAccessStatus != .authorized {
                        Button("設定で許可") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    } else {
                        AppleMusicMembershipRow()
                    }
                } header: {
                    Text("Apple Music")
                } footer: {
                    Text("アプリの中で曲を再生するには、Apple Musicのメンバーシップが必要です。Apple Accountは、iPhoneでサインインしているものを使います。")
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { model.isAutoRecordingEnabled },
                    set: { enabled in Task { await model.setAutoRecording(enabled) } })) {
                    SettingLabel("常時記録", symbol: "record.circle", tint: .red)
                }
                Stepper(value: $crossfade, in: 0...12) {
                    SettingLabel("クロスフェード", symbol: "waveform", tint: .pink) {
                        Text("\(Int(crossfade))秒")
                    }
                }
                .onChange(of: crossfade) { Task { await model.restartRecording() } }
                LabeledContent {
                    Text(locationStatus)
                } label: {
                    SettingLabel("位置情報", symbol: "location.fill", tint: .blue)
                }
            } header: {
                Text("記録")
            } footer: {
                Text("アプリを開いていなくても記録を続けます。位置情報を「常に」にすると、iOSにアプリを終了されても移動したときに記録が再開し、Dynamic Islandの位置情報の表示も出ません。クロスフェードは音楽アプリ（Spotifyまたはミュージック）と同じ秒数にしてください（変えると、そのとき再生中の曲は記録されません）。")
            }

            Section {
                Toggle(isOn: Binding(
                    get: { model.isRoadMatchingEnabled },
                    set: { model.setRoadMatching($0) })) {
                    SettingLabel("道に沿って補正", symbol: "road.lanes", tint: .green)
                }
                Toggle(isOn: Binding(
                    get: { model.isRailMatchingEnabled },
                    set: { model.setRailMatching($0) })) {
                    SettingLabel("電車の区間は線路に合わせる", symbol: "tram.fill", tint: .teal)
                }
                .disabled(!model.isRoadMatchingEnabled)
                if model.isMotionAvailable {
                    Toggle(isOn: Binding(
                        get: { model.isMotionMatchingEnabled && model.motionAuthorization != .denied
                            && model.motionAuthorization != .restricted },
                        set: { enabled in Task { await model.setMotionMatching(enabled) } })) {
                        SettingLabel("歩数と動きで補正", symbol: "figure.walk", tint: .orange)
                    }
                    .disabled(!model.isRoadMatchingEnabled || model.motionAuthorization == .denied
                              || model.motionAuthorization == .restricted)
                    if model.motionAuthorization == .denied {
                        Button("設定で「モーションとフィットネス」を許可") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .font(.subheadline)
                    }
                }
            } header: {
                Text("ルートの補正")
            } footer: {
                Text("GPSの揺れでずれたルートを道に、電車に乗っていた区間を線路に沿わせます。オフにするとGPSのままのルートに戻ります。歩数と動きで補正すると、iPhoneが記録している歩いた距離・止まっていた時間・乗り物に乗っていた時間から、通った道をより正確に選びます（このiPhoneの中だけで使います）。")
            }

            Section {
                Toggle(isOn: $showsLyrics) {
                    SettingLabel("歌詞を表示", symbol: "quote.bubble", tint: .purple)
                }
                Toggle(isOn: $showsLyricsOnMap) {
                    SettingLabel("地図にも歌詞を表示", symbol: "map", tint: .purple)
                }
                .disabled(!showsLyrics)
                Toggle(isOn: $sweepsLyrics) {
                    SettingLabel("歌詞を塗り進める", symbol: "text.word.spacing", tint: .purple)
                }
                .disabled(!showsLyrics)
            } header: {
                Text("歌詞")
            } footer: {
                Text("時刻付きの歌詞が見つかった曲だけ、再生位置に合わせて歌詞を出します。「歌詞を塗り進める」をオフにすると、歌っている行を1文字ずつ白くせず、行全体を白で出します。")
            }

            Section {
                NavigationLink {
                    ExternalServicesView()
                } label: {
                    SettingLabel("外部に送る情報", symbol: "hand.raised.fill", tint: .gray)
                }
            }

            Section {
                // 設定は地図の上に重ねて開いているので、閉じてから出す（閉じないと設定の下に隠れる）
                Button("使い方をもう一度見る") {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onboardingCompleted = false }
                }
            }

            // 開発・デバッグ用の項目は1ページにまとめ、デバッグビルドだけに出す（一般に配るビルドには出さない）
            #if DEBUG
            Section {
                NavigationLink {
                    DeveloperSettingsView()
                } label: {
                    SettingLabel("開発者向け", symbol: "hammer.fill", tint: .gray)
                }
            } footer: {
                Text("非公式の歌詞の取得元・疑似再生・デモの記録・診断。デバッグビルドだけに出ます。")
            }
            #endif
        }
        .navigationTitle("設定")
    }

    private var locationStatus: String {
        let permission = model.locationPermission
        switch permission.state {
        case .ready: return permission.isAlways ? "常に" : "使用中のみ"
        case .reducedAccuracy: return "おおまか"
        case .denied: return "許可しない"
        case .restricted: return "制限あり"
        case .notDetermined: return "未設定"
        }
    }
}

/// 設定の項目名。iOS の設定アプリと同じく、色の付いた角丸の中に記号を置く
struct SettingLabel<Trailing: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    var trailing: Trailing

    init(_ title: String, symbol: String, tint: Color, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title)
            Spacer(minLength: 8)
            trailing.foregroundStyle(.secondary)
        }
    }
}

/// 再生履歴（記録対象外も含めた判定結果の一覧）
struct PlayHistoryView: View {
    @Query(sort: \TrackPlayRecord.observedAt, order: .reverse) private var plays: [TrackPlayRecord]

    var body: some View {
        List {
            if plays.isEmpty {
                Text("まだ記録がありません").foregroundStyle(.secondary)
            }
            ForEach(plays) { play in
                PlayRow(play: play)
            }
        }
        .navigationTitle("再生履歴")
        .toolbar {
            // 曲名などSpotifyから取った情報の提供元（ガイドライン）
            ToolbarItem(placement: .topBarTrailing) { SpotifyMark(size: 21) }
        }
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
            if let url = MusicLinks.trackURL(play.trackID) {
                Link(destination: url) {
                    Label(MusicService.of(trackID: play.trackID) == .appleMusic ? "ミュージックで開く" : "LISTEN ON SPOTIFY",
                          systemImage: "arrow.up.right")
                }
            }
        }
    }

    private var statusLabel: String {
        play.isEstimated ? "推定・\(baseStatusLabel)" : baseStatusLabel
    }

    private var baseStatusLabel: String {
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


/// Apple Music のメンバーシップの有無。登録していなければ、その場で登録の画面を出せる
private struct AppleMusicMembershipRow: View {
    @State private var subscription: MusicSubscription?
    @State private var showsOffer = false

    var body: some View {
        Group {
            LabeledContent {
                Text(subscription.map { $0.canPlayCatalogContent ? "登録済み" : "未登録" } ?? "確認中")
            } label: {
                SettingLabel("メンバーシップ", symbol: "person.badge.key", tint: .pink)
            }
            if subscription?.canPlayCatalogContent == false, subscription?.canBecomeSubscriber == true {
                Button("Apple Musicに登録") { showsOffer = true }
            }
        }
        .musicSubscriptionOffer(isPresented: $showsOffer)
        .task {
            await AppleMusicCatalog.shared.refreshSubscription()
            subscription = AppleMusicCatalog.shared.subscription
            for await update in MusicSubscription.subscriptionUpdates {
                subscription = update
            }
        }
    }
}
