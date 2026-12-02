import MapKit
import Photos
import SoundWalkCore
import SwiftData
import SwiftUI

/// 記録の一覧（日ごと）。日を選ぶと、その日の地図と曲・地図で開く・ルートの再生・プレイリストに保存・GPX・削除
struct RecordsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.timeZone) private var timeZone
    @State private var days = RecordDayLoader()
    @State private var reloadAttempts = 0

    private struct ReloadRequest: Equatable {
        let revision: RecordDayLoader.Revision
        let attempt: Int
    }

    var body: some View {
        let revision = days.revision(in: timeZone)
        List {
            Section {
                NavigationLink {
                    WeeklyRecapView()
                } label: {
                    Label("振り返り（週・月・年）", systemImage: "sparkles")
                }
            }
            if days.refreshFailed {
                Button("記録をもう一度読み込む", systemImage: "arrow.clockwise") { reloadAttempts += 1 }
            }
            if let page = days.page(in: timeZone) {
                if page.days.isEmpty && !days.refreshFailed {
                    ContentUnavailableView {
                        Label { Text("まだ記録がありません") } icon: { FootnoteLogo(style: .glyph, size: 48) }
                    } description: {
                        Text("曲を聴きながら歩くと、ここに日ごとに並びます")
                    }
                }
                ForEach(page.days) { day in
                    NavigationLink {
                        DayRecordView(day: day.day)
                    } label: {
                        RecordDayRow(day: day)
                    }
                }
                if let olderDay = page.olderDay {
                    if days.earlierFailed {
                        Button("以前の記録をもう一度読み込む", systemImage: "arrow.clockwise") { days.retryEarlier() }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("以前の記録を読み込み中")
                            .task(id: olderDay) { await days.loadEarlier(olderDay, in: timeZone, container: context.container) }
                    }
                }
            }
        }
        .appBottomBarSafeArea()
        .navigationTitle("記録")
        .taskAfterNavigationAppearance(id: ReloadRequest(revision: revision, attempt: reloadAttempts)) {
            await days.refresh(revision, in: context.container)
        }
    }
}

private struct RecordDayRow: View {
    let day: RecordDay

    var body: some View {
        HStack(spacing: 12) {
            // ジャケットを3枚まで重ねる
            ZStack(alignment: .leading) {
                ForEach(Array(day.artworkURLs.enumerated().reversed()), id: \.offset) { index, url in
                    Artwork(url: url, size: 44, cornerRadius: 6, releasesWhenHidden: true)
                        .shadow(color: .black.opacity(0.15), radius: 2, x: 1)
                        .offset(x: CGFloat(index) * 12)
                }
            }
            .frame(width: 44 + 24, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(RecordDay.title(day.day)).font(.headline)
                Text("\(day.count)曲・\(TimeText.distance(day.distanceMeters))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// 1日の記録。地図・曲の並び・操作
struct DayRecordView: View {
    let day: Date

    @Environment(AppModel.self) private var model
    @Environment(\.appNavigation) private var navigation
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.isAppPageActive) private var pageIsActive
    @State private var record = DayRecordSnapshot()
    /// 地図と共有に使う線を裏で用意する。再生用の時刻付き座標は保持しない。
    @State private var routes: [DayRoute]?
    @State private var mapImage: UIImage?
    @State private var finishedMap = false
    @State private var gpxRequest: UUID?
    @State private var showsReplay = false
    @State private var asksPlaylistName = false
    @State private var playlistName = ""
    @State private var isCreatingPlaylist = false
    @State private var createdPlaylistURL: URL?
    @State private var confirmsDeleteDay = false
    @State private var isDeletingDay = false
    @State private var message: String?
    /// 一覧に出す曲の数（曲がとても多い日でも、一覧を作り直すのが重くならないように少しずつ）
    @State private var visibleCount = 100
    /// 曲を聴きながら歩いている間に撮った写真（写真の読み込みを許可したときだけ）
    @State private var photos: [WalkPhoto] = []
    @State private var photoStatus = WalkPhotos.status
    @State private var selectedPhoto: WalkPhoto?

    init(day: Date) {
        self.day = Calendar.current.startOfDay(for: day)
    }

    private var plays: [DayRecordPlay] { record.plays }

    var body: some View {
        List {
            Section {
                // 曲が多い日でも軽いよう、地図に線を載せずに1枚の画像にする（動かして見るのは「地図で開く」）
                Group {
                    if let mapImage {
                        Image(uiImage: mapImage).resizable().scaledToFill()
                    } else if routes?.isEmpty == true {
                        ContentUnavailableView("ルートがありません", systemImage: "map")
                    } else if finishedMap {
                        ContentUnavailableView("地図を表示できません", systemImage: "map")
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                    .frame(height: 260)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .listRowInsets(EdgeInsets())
                HStack {
                    stat("\(plays.count)", "曲")
                    Divider()
                    stat(TimeText.distance(record.distanceMeters), "移動した距離")
                    Divider()
                    stat(timeSpan ?? "—", "時間")
                }
                .frame(maxWidth: .infinity)
            }

            photoSection

            Section {
                actionButton("地図で開く", symbol: "map") {
                    model.mapDayRequest = day
                    navigation?.show(.map)
                }
                actionButton("ルートを再生", symbol: "play.circle") { showsReplay = true }
                    .disabled(routes?.isEmpty ?? true)
                actionButton(isCreatingPlaylist ? "プレイリストを作成中…" : "Apple Music のプレイリストに保存",
                             symbol: "music.note.list") {
                    playlistName = "\(day.formatted(.dateTime.month().day()))の散歩"
                    asksPlaylistName = true
                }
                .disabled(isCreatingPlaylist || !record.hasCatalogTracks)
                // 地図に曲ごとの色の線とジャケットを載せた1枚の画像（確かめる画面を出してから送る）
                actionButton("画像で共有", symbol: "photo.on.rectangle.angled") {
                    WalkShareView.present(WalkShareData(day: day, plays: plays, routes: routes ?? [],
                                                       distanceMeters: record.distanceMeters, timeSpan: timeSpan))
                }
                .disabled(plays.isEmpty || routes == nil)
                if routes?.isEmpty == false {
                    Button { gpxRequest = UUID() } label: {
                        Label("GPX で書き出す", systemImage: "square.and.arrow.up")
                    }
                    .disabled(gpxRequest != nil)
                }
            }

            Section("聴いた曲") {
                ForEach(plays.prefix(visibleCount)) { play in
                    HStack(spacing: 12) {
                        Artwork(url: play.artworkURL, size: 40, cornerRadius: 5, releasesWhenHidden: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(play.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            // 今鳴っている曲なら「再生中」も
                            let now = model.coordinator.nowPlaying
                            NowPlayingText.subtitle(play.artist,
                                                    isCurrent: now?.isSameSong(id: play.trackID, title: play.title,
                                                                               artist: play.artist) == true,
                                                    isPlaying: now?.isPlaying == true, color: .pink)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(TimeText.clock(play.startedAt))
                            if let meters = play.distanceMeters { Text(TimeText.distance(meters)) }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    model.deletePlays(offsets.map { plays[$0].playID })
                }
                if plays.count > visibleCount {
                    Button("さらに表示（残り\(plays.count - visibleCount)曲）") { visibleCount += 100 }
                }
            }
        }
        .appBottomBarSafeArea()
        .navigationTitle(RecordDay.title(day))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("この日の記録を消す", systemImage: "trash", role: .destructive) { confirmsDeleteDay = true }
                } label: {
                    if isDeletingDay {
                        ProgressView().accessibilityLabel("記録を削除中")
                    } else {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                .accessibilityIdentifier("records.day.actions")
                .disabled(isDeletingDay)
            }
        }
        .confirmationDialog("この日の記録を消しますか？", isPresented: $confirmsDeleteDay, titleVisibility: .visible) {
            Button("曲と歩いた道をすべて消す", role: .destructive) {
                guard !isDeletingDay else { return }
                isDeletingDay = true
                Task {
                    defer { isDeletingDay = false }
                    if await model.deleteDay(day) { dismiss() }
                }
            }
        } message: {
            Text("この日に聴いた曲・歩いた道・再生の記録を消します。元に戻せません。")
        }
        .alert("プレイリストの名前", isPresented: $asksPlaylistName) {
            TextField("名前", text: $playlistName)
            Button("保存") { createPlaylist() }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("この日に聴いた曲を、聴いた順に Apple Music のライブラリに保存します")
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            if let url = createdPlaylistURL {
                Button("ミュージックで開く") { openURL(url) }
            }
            Button("OK", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showsReplay) {
            RouteReplayView(day: day, record: record)
        }
        .sheet(item: $selectedPhoto) { photo in
            WalkPhotoDetail(photo: photo, play: plays.first { $0.playID == photo.playID })
        }
        .task(id: RecordChanges.shared.deletions) { await load() }
        .task(id: pageIsActive ? gpxRequest : nil) {
            if pageIsActive, let request = gpxRequest { await exportGPX(request) }
        }
    }

    /// 散歩中に撮った写真。許可していなければ、出すためのボタン（押したときに許可を聞く）
    @ViewBuilder
    private var photoSection: some View {
        if !photos.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                            Button { selectedPhoto = photo } label: {
                                WalkPhotoImage(photo: photo)
                                    .frame(width: 88, height: 88)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(alignment: .topLeading) {
                                        Text("\(index + 1)")
                                            .font(.caption2.bold())
                                            .foregroundStyle(RoutePalette.color(at: photo.colorIndex))
                                            .frame(width: 20, height: 20)
                                            .background(.white, in: Circle())
                                            .padding(4)
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("写真 \(index + 1)・\(photo.takenAt.formatted(.dateTime.hour().minute()))")
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            } header: {
                Text("散歩中に撮った写真")
            } footer: {
                Text("写真を押すと、撮ったときに聴いていた曲が分かります。地図の番号は写真の場所です。")
            }
        } else if photoStatus == .notDetermined, routes?.isEmpty == false {
            Section {
                Button {
                    Task {
                        _ = await WalkPhotos.requestAccess()
                        photoStatus = WalkPhotos.status
                        await loadPhotos()
                    }
                } label: {
                    Label("散歩中に撮った写真を地図に出す", systemImage: "photo.on.rectangle")
                }
            } footer: {
                Text("曲を聴きながら歩いている間に撮った写真を、撮った場所に番号で出します。写真はこの iPhone の中で読むだけで、どこにも送りません。")
            }
        }
    }

    /// 写真を探し、地図の画像に番号を付けて描き直す
    private func loadPhotos() async {
        guard let routes, WalkPhotos.canRead else { return }
        let deletions = RecordChanges.shared.deletions
        let photos = await WalkPhotos.find(in: routes, container: context.container)
        guard !Task.isCancelled, deletions == RecordChanges.shared.deletions else { return }
        self.photos = photos
        await drawMap()
    }

    private func drawMap() async {
        let lines = (routes ?? []).flatMap { route in
            route.lines.map { RouteSnapshot.Line(points: $0, color: UIColor(RoutePalette.color(at: route.colorIndex))) }
        }
        let markers = photos.enumerated().map { index, photo in
            RouteSnapshot.Marker(point: photo.coordinate, label: "\(index + 1)",
                                 color: UIColor(RoutePalette.color(at: photo.colorIndex)))
        }
        let deletions = RecordChanges.shared.deletions
        let image = await RouteSnapshot.image(lines: lines, markers: markers, size: CGSize(width: 400, height: 260),
                                              dark: false, lineWidth: 4)
        guard !Task.isCancelled, deletions == RecordChanges.shared.deletions else { return }
        mapImage = image
        finishedMap = true
    }

    private var timeSpan: String? {
        guard let start = record.startedAt, let end = record.endedAt else { return nil }
        return "\(TimeText.clock(start))〜\(TimeText.clock(end))"
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func actionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
    }

    private func createPlaylist() {
        let name = playlistName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        isCreatingPlaylist = true
        Task {
            defer { isCreatingPlaylist = false }
            do {
                createdPlaylistURL = try await AppleMusicCatalog.shared.createPlaylist(
                    name: name, description: "Strolly で記録した、\(RecordDay.title(day))に歩きながら聴いた曲",
                    songIDs: plays.map(\.trackID))
                message = "「\(name)」を保存しました"
            } catch {
                createdPlaylistURL = nil
                TopBanner.shared.report(error)
            }
        }
    }

    private func load() async {
        let container = context.container
        let day = day
        let deletions = RecordChanges.shared.deletions
        let listWorker = Task.detached(priority: .userInitiated) {
            try DayRecordSnapshot.load(day: day, in: ModelContext(container))
        }
        let record = await withTaskCancellationHandler(operation: { try? await listWorker.value },
                                                       onCancel: { listWorker.cancel() }) ?? DayRecordSnapshot()
        guard !Task.isCancelled, deletions == RecordChanges.shared.deletions else { return }
        self.record = record
        routes = nil
        gpxRequest = nil
        mapImage = nil
        finishedMap = false
        photos = []

        let routeWorker = Task.detached(priority: .userInitiated) {
            try record.mapRoutes(day: day, in: ModelContext(container))
        }
        let routes = await withTaskCancellationHandler(operation: { try? await routeWorker.value },
                                                       onCancel: { routeWorker.cancel() }) ?? []
        guard !Task.isCancelled, deletions == RecordChanges.shared.deletions else { return }
        self.routes = routes
        if WalkPhotos.canRead {
            await loadPhotos()
        } else if !routes.isEmpty {
            await drawMap()
        }
    }

    private func exportGPX(_ request: UUID) async {
        defer { if gpxRequest == request { gpxRequest = nil } }
        guard routes?.isEmpty == false, !Task.isCancelled else { return }
        let container = context.container
        let record = record
        let day = day
        let deletions = RecordChanges.shared.deletions
        let worker = Task.detached(priority: .userInitiated) {
            try record.writeGPX(day: day, in: ModelContext(container))
        }
        do {
            let file = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                            onCancel: { worker.cancel() })
            let directory = file.deletingLastPathComponent()
            guard !Task.isCancelled, pageIsActive, gpxRequest == request, deletions == RecordChanges.shared.deletions else {
                try? FileManager.default.removeItem(at: directory)
                return
            }
            ActivityShare.present(temporaryFile: file, removing: directory)
        } catch {
            if !Task.isCancelled, gpxRequest == request, deletions == RecordChanges.shared.deletions {
                TopBanner.shared.error("GPXファイルを作成できませんでした")
            }
        }
    }
}
