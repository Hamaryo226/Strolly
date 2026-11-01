import MapKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// 記録の一覧（日ごと）。日を選ぶと、その日の地図と曲・地図で開く・ルートの再生・プレイリストに保存・GPX・削除
struct RecordsView: View {
    @Environment(\.modelContext) private var context
    /// 日ごとのまとめ。開いたとき（戻ってきたときも）に読む。記録は数千曲になるので、`@Query` で保存のたびに
    /// 読み直すと重い（再生状態は数秒ごとに保存される）
    @State private var days: [RecordDay] = []
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                NavigationLink {
                    WeeklyRecapView()
                } label: {
                    Label("振り返り（週・月・年）", systemImage: "sparkles")
                }
            }
            if loaded && days.isEmpty {
                ContentUnavailableView {
                    Label { Text("まだ記録がありません") } icon: { FootnoteLogo(style: .glyph, size: 48) }
                } description: {
                    Text("曲を聴きながら歩くと、ここに日ごとに並びます")
                }
            }
            ForEach(days) { day in
                NavigationLink {
                    DayRecordView(day: day.day)
                } label: {
                    RecordDayRow(day: day)
                }
            }
        }
        .navigationTitle("記録")
        .onAppear(perform: load)
    }

    private func load() {
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.statusRaw == processed }))) ?? []
        days = RecordDay.group(plays)
        loaded = true
    }
}

/// 1日分の記録のまとめ
struct RecordDay: Identifiable {
    let day: Date
    let count: Int
    let distanceMeters: Double
    /// 最初に聴いた3曲のジャケット
    let artworkURLs: [URL?]
    var id: Date { day }

    /// 新しい日から
    static func group(_ plays: [TrackPlayRecord]) -> [RecordDay] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: plays) { calendar.startOfDay(for: $0.observedAt) }
        return grouped.map { day, plays in
            let ordered = plays.sorted { $0.observedAt < $1.observedAt }
            return RecordDay(day: day, count: plays.count, distanceMeters: plays.compactMap(\.distanceMeters).reduce(0, +),
                             artworkURLs: ordered.prefix(3).map(\.artworkURL))
        }
        .sorted { $0.day > $1.day }
    }

    static func title(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "今日" }
        if calendar.isDateInYesterday(day) { return "昨日" }
        let sameYear = calendar.isDate(day, equalTo: Date(), toGranularity: .year)
        return sameYear ? day.formatted(.dateTime.month().day().weekday(.abbreviated))
            : day.formatted(.dateTime.year().month().day().weekday(.abbreviated))
    }
}

private struct RecordDayRow: View {
    let day: RecordDay

    var body: some View {
        HStack(spacing: 12) {
            // ジャケットを3枚まで重ねる
            ZStack(alignment: .leading) {
                ForEach(Array(day.artworkURLs.enumerated().reversed()), id: \.offset) { index, url in
                    Artwork(url: url, size: 44, cornerRadius: 6)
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
    @Environment(\.showAppPage) private var showAppPage
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    /// その日の曲（開いたときに読む。`@Query` だと保存のたびに読み直して重い）
    @State private var plays: [TrackPlayRecord] = []
    /// ルート（読み込み・点を減らすのは重いので、開いたときに裏で1回だけ。曲が多い日でも画面を止めない）
    @State private var routes: [DayRoute]?
    @State private var mapImage: UIImage?
    @State private var gpxURL: URL?
    @State private var showsReplay = false
    @State private var asksPlaylistName = false
    @State private var playlistName = ""
    @State private var isCreatingPlaylist = false
    @State private var createdPlaylistURL: URL?
    @State private var confirmsDeleteDay = false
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

    private func loadPlays() {
        let start = day
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start
        let processed = TrackPlayStatus.processed.rawValue
        plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= start && $0.observedAt < end },
            sortBy: [SortDescriptor(\.observedAt)]))) ?? []
    }


    var body: some View {
        List {
            Section {
                // 曲が多い日でも軽いよう、地図に線を載せずに1枚の画像にする（動かして見るのは「地図で開く」）
                Group {
                    if let mapImage {
                        Image(uiImage: mapImage).resizable().scaledToFill()
                    } else if routes?.isEmpty == true {
                        ContentUnavailableView("ルートがありません", systemImage: "map")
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
                    stat(TimeText.distance(plays.compactMap(\.distanceMeters).reduce(0, +)), "移動した距離")
                    Divider()
                    stat(timeSpan, "時間")
                }
                .frame(maxWidth: .infinity)
            }

            photoSection

            Section {
                actionButton("地図で開く", symbol: "map") {
                    model.mapDayRequest = day
                    showAppPage?(.map)
                }
                actionButton("ルートを再生", symbol: "play.circle") { showsReplay = true }
                    .disabled(routes?.isEmpty ?? true)
                actionButton(isCreatingPlaylist ? "プレイリストを作成中…" : "Apple Music のプレイリストに保存",
                             symbol: "music.note.list") {
                    playlistName = "\(day.formatted(.dateTime.month().day()))の散歩"
                    asksPlaylistName = true
                }
                .disabled(isCreatingPlaylist || !plays.contains { MusicLinks.isCatalogID($0.trackID) })
                // 地図に曲ごとの色の線とジャケットを載せた1枚の画像（確かめる画面を出してから送る）
                actionButton("画像で共有", symbol: "photo.on.rectangle.angled") {
                    WalkShareView.present(WalkShareData(day: day, plays: plays, routes: routes ?? [], timeSpan: timeSpan == "—" ? nil : timeSpan))
                }
                .disabled(plays.isEmpty || routes == nil)
                if let gpxURL {
                    ShareLink(item: gpxURL) {
                        Label("GPX で書き出す", systemImage: "square.and.arrow.up")
                    }
                }
            }

            Section("聴いた曲") {
                ForEach(plays.prefix(visibleCount)) { play in
                    HStack(spacing: 12) {
                        Artwork(url: play.artworkURL, size: 40, cornerRadius: 5)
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
                    model.deletePlays(offsets.map { plays[$0] })
                    loadPlays()
                    Task { await prepareRoutes() }
                }
                if plays.count > visibleCount {
                    Button("さらに表示（残り\(plays.count - visibleCount)曲）") { visibleCount += 100 }
                }
            }
        }
        .navigationTitle(RecordDay.title(day))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("この日の記録を消す", systemImage: "trash", role: .destructive) { confirmsDeleteDay = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("この日の記録を消しますか？", isPresented: $confirmsDeleteDay, titleVisibility: .visible) {
            Button("曲と歩いた道をすべて消す", role: .destructive) {
                model.deleteDay(day)
                dismiss()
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
            RouteReplayView(items: replayItems)
        }
        .sheet(item: $selectedPhoto) { photo in
            WalkPhotoDetail(photo: photo, play: plays.first { $0.playID == photo.playID })
        }
        .task {
            loadPlays()
            await prepareRoutes()
        }
    }

    /// 散歩中に撮った写真。許可していなければ、出すためのボタン（押したときに許可を聞く）
    @ViewBuilder
    private var photoSection: some View {
        if !photos.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                            Button { selectedPhoto = photo } label: {
                                WalkPhotoImage(id: photo.id, side: 88)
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
        photos = await WalkPhotos.find(in: routes)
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
        mapImage = await RouteSnapshot.image(lines: lines, markers: markers, size: CGSize(width: 400, height: 260),
                                             dark: false, lineWidth: 4)
    }

    private var timeSpan: String {
        guard let start = plays.compactMap(\.startedAt).min(), let end = plays.compactMap(\.endedAt).max() else { return "—" }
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

    private var replayItems: [ReplayItem] {
        let byID = Dictionary(uniqueKeysWithValues: plays.map { ($0.playID, $0) })
        return (routes ?? []).compactMap { route in
            byID[route.id].map { ReplayItem(play: $0, colorIndex: route.colorIndex, points: route.points) }
        }
    }

    /// ルートを読み、地図に描く線（点を減らしたもの）と GPX のファイルを作る（共有のボタンはファイルの場所を先に渡す）
    private func prepareRoutes() async {
        let sources = plays.enumerated().compactMap { index, play in
            play.routeData.map { (id: play.playID, index: index, data: $0, name: "\(play.title) — \(play.artist)") }
        }
        let stamp = day.formatted(.iso8601.year().month().day())
        let (routes, gpx) = await Task.detached(priority: .userInitiated) { () -> ([DayRoute], URL?) in
            var routes: [DayRoute] = []
            var tracks: [GPXWriter.Track] = []
            for source in sources {
                guard let route = try? JSONDecoder().decode(PlayRoute.self, from: source.data) else { continue }
                let points = route.segments.flatMap(\.points).sorted { $0.timestamp < $1.timestamp }
                guard points.count >= 2 else { continue }
                let lines = route.polylines.filter { $0.count >= 2 }
                    .map { LineSimplifier.simplify($0, toleranceMeters: 3) }
                routes.append(DayRoute(id: source.id, colorIndex: source.index, lines: lines, points: points))
                tracks.append(GPXWriter.Track(name: source.name, route: route))
            }
            guard !tracks.isEmpty else { return (routes, nil) }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Strolly-\(stamp).gpx")
            do {
                try GPXWriter.gpx(name: "Strolly \(stamp)", tracks: tracks).write(to: url, atomically: true, encoding: .utf8)
                return (routes, url)
            } catch {
                return (routes, nil)
            }
        }.value
        self.routes = routes
        gpxURL = gpx
        if WalkPhotos.canRead { photos = await WalkPhotos.find(in: routes) }
        await drawMap()
    }
}

/// 1曲のルート（地図に描く線と、たどり直すための時刻付きの点）
struct DayRoute: Sendable {
    let id: UUID
    let colorIndex: Int
    /// 点を減らした線（画像に描く）
    let lines: [[GeoPoint]]
    let points: [TimedCoordinate]
}
