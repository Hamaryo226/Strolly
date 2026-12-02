import CoreMotion
import MusicKit
import SoundWalkCore
import SwiftData
import SwiftUI

enum HomeRoute: Hashable {
    case settings, appleMusic, audioQuality, musicConnection
    case recording, homeRecording, recordingLimits, notifications, lyrics
    case data, records, playHistory, backup, externalServices, developer, movementLog

    // 各ページはナビゲーションパスで区別される。遷移先に他の設定ページのビュー型を持ち込まない。
    func destination(playCount: SettingsPlayCount) -> some View {
        page(playCount: playCount).settingsPage()
    }

    private func page(playCount: SettingsPlayCount) -> AnyView {
        switch self {
        case .settings: AnyView(HistoryView(playCount: playCount))
        case .appleMusic: AnyView(AppleMusicSettingsView())
        case .audioQuality: AnyView(AppleMusicAudioQualityView())
        case .musicConnection: AnyView(AppleMusicConnectionSettingsView())
        case .recording: AnyView(RecordingSettingsView())
        case .homeRecording: AnyView(HomeRecordingSettings())
        case .recordingLimits: AnyView(RecordingLimitsView())
        case .notifications: AnyView(NotificationSettingsView())
        case .lyrics: AnyView(LyricsSettingsView())
        case .data: AnyView(DataSettingsView(playCount: playCount))
        case .records: AnyView(RecordsView())
        case .playHistory: AnyView(PlayHistoryView())
        case .backup: AnyView(RecordBackupView())
        case .externalServices: AnyView(ExternalServicesView())
        case .developer: AnyView(DeveloperSettingsView())
        case .movementLog: AnyView(MovementLogExportView())
        }
    }
}

/// 設定。iOS の設定アプリと同じく、まとまりごとの項目ボタンを並べ、中身は1つ下のページに置く
/// （Apple Music・記録とルート・通知・歌詞・データ）。設定の中では下のタブバーを出さない
struct HistoryView: View {
    let playCount: SettingsPlayCount
    /// 「1.0 (2)」の形のバージョン
    private static let version: String = {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }()

    @Environment(AppModel.self) private var model
    @AppStorage("onboardingCompleted") private var onboardingCompleted = true
    @AppStorage(LyricsSettings.key) private var showsLyrics = true
    @Environment(\.dismiss) private var dismiss
    /// 開発者向けのページを出すか（デバッグビルドと TestFlight のビルド）
    @State private var showsDeveloperTools = BuildChannel.isDebug

    var body: some View {
        List {
            Section {
                NavigationLink(value: HomeRoute.appleMusic) {
                    SettingLabel("Apple Music", symbol: "music.note", tint: .pink) {
                        Text(model.musicAccessStatus == .authorized ? "許可" : "未許可")
                    }
                }
                NavigationLink(value: HomeRoute.recording) {
                    SettingLabel("記録とルート", symbol: "record.circle", tint: .red) {
                        Text(model.isAutoRecordingEnabled ? "常時記録" : "オフ")
                    }
                }
                NavigationLink(value: HomeRoute.notifications) {
                    SettingLabel("通知とライブアクティビティ", symbol: "bell.badge.fill", tint: .orange)
                }
                NavigationLink(value: HomeRoute.lyrics) {
                    SettingLabel("歌詞", symbol: "quote.bubble", tint: .purple) {
                        Text(showsLyrics ? "オン" : "オフ")
                    }
                }
            }

            Section {
                NavigationLink(value: HomeRoute.data) {
                    SettingLabel("データ", symbol: "square.stack.3d.up.fill", tint: .blue) {
                        SettingsPlayCountLabel(model: playCount)
                    }
                }
                NavigationLink(value: HomeRoute.externalServices) {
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

            // 開発・デバッグ用の項目は1ページにまとめ、デバッグビルドと TestFlight のビルドだけに出す（App Store では出さない）
            if showsDeveloperTools {
                Section {
                    NavigationLink(value: HomeRoute.developer) {
                        SettingLabel("開発者向け", symbol: "hammer.fill", tint: .gray)
                    }
                } footer: {
                    Text("移動ログの書き出し・診断（デバッグビルドでは、疑似再生・デモの記録も）。テスト用のビルドだけに出ます。")
                }
            }

            // いちばん下に、アプリのマークと名前・バージョン
            Section {
            } footer: {
                VStack(spacing: 4) {
                    FootnoteLockup(size: 15)
                    Text(Self.version).font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .accessibilityElement(children: .combine)
            }
        }
        .navigationTitle("設定")
        .modifier(SettingsPlayCountRefresh(model: playCount))
        #if !DEBUG
        .taskAfterNavigationAppearance(id: true) {
            guard !showsDeveloperTools else { return }
            let testFlight = await BuildChannel.isTestFlight()
            if !Task.isCancelled, testFlight { showsDeveloperTools = true }
        }
        #endif
    }
}

extension View {
    /// 設定内では、ホームのナビゲーションが下のバーを隠すので余白も不要。
    func settingsPage() -> some View {
        environment(\.appBottomBarClearance, 0)
    }
}

/// 設定 > Apple Music（ミュージックへのアクセス・メンバーシップ）
private struct AppleMusicSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @AppStorage(AutoPlay.key) private var autoPlay = true
    @State private var isVisible = false

    var body: some View {
        List {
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
                    AppleMusicMembershipRow(checksSubscription: isVisible)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("SoundWalkで再生した曲を記録します。再生にはApple Musicのメンバーシップが必要です。ミュージックで利用中のApple Accountを使います。")
                }
            }
            Section {
                LabeledContent("再生方式", value: "アプリ単独で再生")
                Text("SoundWalk専用のキューで再生します。")
                    .font(.subheadline).foregroundStyle(.secondary)
            } header: {
                Text("再生と視聴履歴")
            } footer: {
                Text("「最近再生した項目」への反映には、iPhoneの設定 > アプリ > ミュージック >「視聴履歴を使用」をオンにしてください。集中モードのミュージックフィルタで履歴を無効にしている場合も反映されません。")
            }
            Section {
                NavigationLink(value: HomeRoute.audioQuality) {
                    SettingLabel(AppleMusicAudioQualityView.title, symbol: "waveform", tint: .pink)
                }
                .accessibilityIdentifier("settings.music.audioQuality")
            }
            Section {
                Toggle(isOn: $autoPlay) {
                    SettingLabel("おすすめを自動で追加", symbol: "infinity", tint: .pink)
                }
            } footer: {
                Text("SoundWalkの再生キューの最後に、おすすめを追加します。")
            }
            Section {
                NavigationLink(value: HomeRoute.musicConnection) {
                    SettingLabel("歌詞・動画と認証", symbol: "key.fill", tint: .pink)
                }
            }
        }
        .navigationTitle("Apple Music")
        .onNavigationVisibilityChange { visible in
            if isVisible != visible { isVisible = visible }
        }
    }
}

/// 設定 > 記録とルート。上から、記録のオン・オフ（自宅で休む）・位置情報の許可・曲の判定（クロスフェード）・
/// ルートの補正・記録できる場面の説明。1つの区切りに1つの話だけを置き、説明はその区切りの下に短く書く
private struct RecordingSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @AppStorage("crossfadeSeconds") private var crossfade: Double = 0

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(
                    get: { model.isAutoRecordingEnabled },
                    set: { enabled in Task { await model.setAutoRecording(enabled) } })) {
                    SettingLabel("常時記録", symbol: "record.circle", tint: .red)
                }
                NavigationLink(value: HomeRoute.homeRecording) {
                    SettingLabel("自宅で記録を休む", symbol: "house.fill", tint: .teal) {
                        Text(HomePresence.shared.status)
                    }
                }
            } header: {
                Text("記録")
            } footer: {
                Text("アプリを開いていなくても、曲を聴きながら移動した道を記録します。")
            }

            Section {
                // 許可はiOSの設定でしか変えられないので、押すとこのアプリの設定を開く
                Button(action: openSystemSettings) {
                    SettingLabel("位置情報", symbol: "location.fill", tint: .blue) {
                        HStack(spacing: 4) {
                            Text(locationStatus)
                            Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold))
                        }
                    }
                }
                .foregroundStyle(.primary)
                .accessibilityHint("iOSの設定を開く")
            } footer: {
                Text("「常に」にすると、iOSにアプリを終了されても、移動したときに記録が再開します。Dynamic Islandの位置情報の表示も出ません。")
            }

            Section {
                Stepper(value: $crossfade, in: 0...12) {
                    SettingLabel("クロスフェード", symbol: "waveform", tint: .pink) {
                        Text("\(Int(crossfade))秒")
                    }
                }
                .onChange(of: crossfade) { Task { await model.restartRecording() } }
            } header: {
                Text("曲の判定")
            } footer: {
                Text("ミュージックアプリのクロスフェードと同じ秒数にしてください。変えると、そのとき再生中の曲は記録されません。")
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
                        Button("設定で「モーションとフィットネス」を許可", action: openSystemSettings)
                            .font(.subheadline)
                    }
                }
            } header: {
                Text("ルートの補正")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("GPSの揺れでずれたルートを道に、電車に乗っていた区間を線路に沿わせます。オフにするとGPSのままのルートに戻ります。どの補正も、このiPhoneの中だけで行います。")
                    if model.isMotionAvailable {
                        Text("歩数と動きで補正すると、iPhoneが記録している歩いた距離・止まっていた時間・乗り物に乗っていた時間から、通った道をより正確に選びます。")
                    }
                    Text("線路は、アプリに入れた日本の鉄道のデータを使います（出典：国土数値情報（鉄道データ）（国土交通省）を加工して作成）。")
                }
            }

            Section {
                NavigationLink(value: HomeRoute.recordingLimits) {
                    SettingLabel("記録できる場面・できない場面", symbol: "questionmark.circle", tint: .indigo)
                }
            }
        }
        .navigationTitle("記録とルート")
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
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

/// 設定 > 通知とライブアクティビティ（前に曲を聴いた場所で知らせる・ライブアクティビティ）
private struct NotificationSettingsView: View {
    @State private var notifiesPlaceMemories = PlaceMemories.Settings.isEnabled
    @AppStorage(WalkActivity.Settings.key) private var showsWalkActivity = true

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(get: { notifiesPlaceMemories }, set: { enabled in
                    notifiesPlaceMemories = enabled
                    Task { notifiesPlaceMemories = await PlaceMemories.shared.setEnabled(enabled) }
                })) {
                    SettingLabel("前に曲を聴いた場所で知らせる", symbol: "mappin.and.ellipse", tint: .orange)
                }
            } header: {
                Text("思い出")
            } footer: {
                Text("前に曲を聴いた場所にまた来たら、そのとき聴いた曲を通知で知らせます。通知から、その曲をすぐ再生できます。最近（7日以内）聴いた場所と、よく通る場所は知らせません。場所の見張りは iOS がするので、電池はほとんど使いません。")
            }

            Section {
                Toggle(isOn: $showsWalkActivity) {
                    SettingLabel("ライブアクティビティ", symbol: "figure.walk", tint: .pink)
                }
                .onChange(of: showsWalkActivity) { _, enabled in
                    if !enabled { WalkActivity.end() }
                }
            } footer: {
                Text("アプリの中で曲を再生している間、ロック画面と Dynamic Island に、今の曲と今日の曲数・移動した距離を出します。一時停止して10分たつと消えます。")
            }
        }
        .navigationTitle("通知とライブアクティビティ")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 設定 > 歌詞
private struct LyricsSettingsView: View {
    @AppStorage(LyricsSettings.key) private var showsLyrics = true
    @AppStorage(LyricsSettings.onMapKey) private var showsLyricsOnMap = true
    @AppStorage(LyricsSettings.sweepKey) private var sweepsLyrics = true
    @AppStorage(LyricsSettings.translationKey) private var showsLyricsTranslation = true
    @AppStorage(LyricsSettings.transliterationKey) private var showsLyricsTransliteration = false

    var body: some View {
        List {
            Section {
                Toggle(isOn: $showsLyrics) {
                    SettingLabel("歌詞を表示", symbol: "quote.bubble", tint: .purple)
                }
            } footer: {
                Text("時刻付きの歌詞が見つかった曲だけ、再生位置に合わせて歌詞を出します。")
            }

            Section {
                Toggle(isOn: $showsLyricsOnMap) {
                    SettingLabel("地図にも歌詞を表示", symbol: "map", tint: .purple)
                }
                Toggle(isOn: $sweepsLyrics) {
                    SettingLabel("歌詞を塗り進める", symbol: "text.word.spacing", tint: .purple)
                }
                Toggle(isOn: $showsLyricsTranslation) {
                    SettingLabel("歌詞の訳を表示", symbol: "translate", tint: .purple)
                }
                Toggle(isOn: $showsLyricsTransliteration) {
                    SettingLabel("歌詞の読みを表示", symbol: "character.phonetic", tint: .purple)
                }
            } header: {
                Text("表示")
            } footer: {
                Text("「歌詞を塗り進める」をオフにすると、歌っている行を1文字ずつ白くせず、行全体を白で出します。訳と読み（ローマ字など）は、Apple Musicに用意がある曲だけ、画面いっぱいの歌詞の行の下に出します。")
            }
            .disabled(!showsLyrics)


        }
        .navigationTitle("歌詞")
    }
}

/// 設定 > データ（記録・再生履歴・バックアップ）
private struct DataSettingsView: View {
    let playCount: SettingsPlayCount

    var body: some View {
        List {
            Section {
                NavigationLink(value: HomeRoute.records) {
                    SettingLabel("記録", symbol: "map", tint: .green)
                }
                NavigationLink(value: HomeRoute.playHistory) {
                    SettingLabel("再生履歴", symbol: "clock", tint: .blue) {
                        SettingsPlayCountLabel(model: playCount)
                    }
                }
            } footer: {
                Text("記録は、日ごとに聴いた曲と歩いた道です。再生履歴には、記録しなかった曲（スキップ・シークしたものなど）とその理由も出ます。")
            }

            Section {
                NavigationLink(value: HomeRoute.backup) {
                    SettingLabel("バックアップ", symbol: "externaldrive", tint: .gray)
                }
            }
        }
        .navigationTitle("データ")
        .modifier(SettingsPlayCountRefresh(model: playCount))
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

/// 再生履歴（記録対象外も含めた判定結果の一覧）。
/// 記録は数千件になるので、新しい方から200件ずつ読み、下まで見たら続きを読む
struct PlayHistoryView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var history = PlayHistoryLoader()
    @State private var retry = 0

    private struct Refresh: Equatable {
        let revision: PlayHistoryLoader.Revision
        let retry: Int
    }

    var body: some View {
        let revision = history.revision
        List {
            if history.refreshFailed {
                Button("再生履歴をもう一度読み込む", systemImage: "arrow.clockwise") { retry += 1 }
            }
            if let page = history.page {
                if page.entries.isEmpty && !history.refreshFailed {
                    Text("まだ記録がありません").foregroundStyle(.secondary)
                }
                ForEach(page.entries) { play in
                    PlayRow(play: play)
                        .accessibilityIdentifier("history.record.\(play.id)")
                }
                if let cursor = page.next {
                    if history.nextPageFailed {
                        Button("以前の再生履歴をもう一度読み込む", systemImage: "arrow.clockwise") { history.retryNextPage() }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("以前の再生履歴を読み込み中")
                            .task(id: cursor) { await history.loadNext(after: cursor, in: modelContext.container) }
                    }
                }
            }
        }
        .taskAfterNavigationAppearance(id: Refresh(revision: revision, retry: retry)) {
            await history.refresh(revision, in: modelContext.container)
        }
        .navigationTitle("再生履歴")
        .toolbar {
            // 曲名などの情報の提供元
            ToolbarItem(placement: .topBarTrailing) { AppleMusicMark(size: 21) }
        }
    }
}

private struct PlayRow: View {
    let play: PlayHistoryEntry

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
            // ミュージックでその曲を開く
            if let url = MusicLinks.trackURL(play.trackID) {
                Link(destination: url) {
                    Label(MusicLinks.openLabel(play.trackID), systemImage: "arrow.up.right")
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
    let checksSubscription: Bool
    @State private var subscription = AppleMusicCatalog.shared.subscription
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
        .task(id: checksSubscription) {
            guard checksSubscription, !Task.isCancelled else { return }
            await AppleMusicCatalog.shared.refreshSubscription()
            guard !Task.isCancelled else { return }
            subscription = AppleMusicCatalog.shared.subscription
            for await update in MusicSubscription.subscriptionUpdates {
                subscription = update
            }
        }
    }
}


/// 設定トップと「データ」で、同じ記録件数を同じ更新番号につき一度だけ読む。
@MainActor @Observable
final class SettingsPlayCount {
    private(set) var count: Int?
    @ObservationIgnored private var loadedVersion: Int?
    @ObservationIgnored private var request: (version: Int, task: Task<Void, Never>)?

    func load(version: Int, in container: ModelContainer) async {
        guard !Task.isCancelled, version == RecordChanges.shared.playCountVersion else { return }
        if loadedVersion == version { return }
        if let request, request.version == version {
            await request.task.value
            return
        }
        request?.task.cancel()
        let task = Task(priority: .utility) { [weak self] in
            let worker = Task.detached(priority: .utility) {
                try Task.checkCancellation()
                return try ModelContext(container).fetchCount(FetchDescriptor<TrackPlayRecord>())
            }
            let count = await withTaskCancellationHandler { try? await worker.value } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled else { return }
            self.request = nil
            guard RecordChanges.shared.playCountVersion == version, let count else { return }
            self.loadedVersion = version
            if self.count != count { self.count = count }
        }
        request = (version, task)
        await task.value
    }
}

private struct SettingsPlayCountLabel: View {
    let model: SettingsPlayCount

    var body: some View {
        let count = model.count
        Text(count.map { "\($0)件" } ?? "")
            .accessibilityHidden(count == nil)
    }
}

private struct SettingsPlayCountRefresh: ViewModifier {
    let model: SettingsPlayCount
    @Environment(\.modelContext) private var modelContext

    func body(content: Content) -> some View {
        content.taskAfterNavigationAppearance(id: RecordChanges.shared.playCountVersion) {
            await model.load(version: RecordChanges.shared.playCountVersion, in: modelContext.container)
        }
    }
}
