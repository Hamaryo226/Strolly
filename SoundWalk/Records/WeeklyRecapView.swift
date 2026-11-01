import MapKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// 振り返り（週・月・年）。その間に歩いた地図・曲数・距離・歩いた日数・よく聴いた曲とアーティスト・いちばん歩いた日を1枚にまとめ、
/// 画像にして共有できる（Apple Music Replay の、場所つきの版）。左右の矢印で前の週・月・年も見られる
struct WeeklyRecapView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.displayScale) private var displayScale
    @State private var period = RecapPeriod.week
    @State private var weekStart = RecapPeriod.week.start(of: Date())
    @State private var recap: WeeklyRecap?
    @State private var snapshot: UIImage?
    /// いちばん聴いた曲のジャケット（共有の画像にも描くので、先に読んでおく）
    @State private var artwork: UIImage?
    /// 画面の幅（カードの幅を合わせる）
    @State private var cardSpace: CGFloat = 392

    private var artworkPixels: Int { ArtworkCache.bucket(forPoints: max(1, min(cardSpace - 32, 560) - 40), scale: displayScale) }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                PageHeading("振り返り").padding(.horizontal, 16)
                Picker("期間", selection: $period) {
                    ForEach(RecapPeriod.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                weekPicker
                if let recap, !recap.isEmpty {
                    RecapCard(recap: recap, snapshot: snapshot, artwork: artwork, width: min(cardSpace - 32, 560))
                    // 歩いた道（1色の線）と、よく聴いたアーティスト・ジャンル・曲の画像を、形と色を選んで確かめてから送る
                    Button {
                        RecapShareView.present(RecapShareData(recap: recap))
                    } label: {
                        Label("画像で共有", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.horizontal, 16)
                } else if recap != nil {
                    ContentUnavailableView {
                        Label { Text("この\(period.label)の記録はありません") } icon: { FootnoteLogo(style: .glyph, size: 48) }
                    } description: {
                        Text("曲を聴きながら歩くと、\(period.label)ごとにまとまります")
                    }
                        .padding(.top, 40)
                }
            }
            .padding(.vertical, 12)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardSpace = $0 }
        .background(Color(uiColor: .systemGroupedBackground))
        // 見出しは中身の先頭に置き、送っても上のバーに画面名を出さない（戻るボタンだけ残す）
        .navigationTitle("振り返り")
        .hidesBarTitle()
        .task(id: artworkPixels) {
            guard let url = recap?.topSongs.first?.artworkURL else { return }
            let image = await ArtworkCache.shared.image(url, pixels: artworkPixels)
            guard !Task.isCancelled, recap?.topSongs.first?.artworkURL == url else { return }
            artwork = image
        }
        .onChange(of: period) { _, period in weekStart = period.start(of: Date()) }
        .task(id: "\(period)-\(weekStart.timeIntervalSince1970)") { await load() }
    }

    private var weekPicker: some View {
        HStack {
            Button { move(-1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("前の\(period.label)")
            Spacer()
            Text(period.title(weekStart)).font(.headline)
            Spacer()
            Button { move(1) } label: { Image(systemName: "chevron.right") }
                .disabled(weekStart >= period.start(of: Date()))
                .accessibilityLabel("次の\(period.label)")
        }
        .font(.title3)
        .padding(.horizontal, 24)
    }

    private func move(_ steps: Int) {
        weekStart = Calendar.current.date(byAdding: period.component, value: steps, to: weekStart) ?? weekStart
    }

    private func load() async {
        let recap = WeeklyRecap(period: period, start: weekStart, context: context)
        self.recap = recap
        snapshot = nil
        guard !recap.isEmpty else { return }
        artwork = nil
        if let url = recap.topSongs.first?.artworkURL {
            artwork = await ArtworkCache.shared.image(url, pixels: artworkPixels)
        }
        // ジャケットがあれば地図は下に横長で、なければ上に大きく（正方形）
        let mapSize = artwork == nil ? CGSize(width: 360, height: 360) : CGSize(width: 400, height: 200)
        snapshot = await recap.mapSnapshot(size: mapSize, color: UIColor(red: 1, green: 0.4, blue: 0.5, alpha: 1))
    }
}

/// 振り返りのカード（画面に出すもの。共有の画像は `WalkShareCard`）。ホームのタイルと同じく、いくつかのカードに分けて並べる:
/// いちばん上は、期間といちばん聴いた曲のジャケットを大きく出したカード（アプリ名は入れない）（背景はそのジャケットを大きくぼかして暗くしたもの。
/// プレイヤーの没入表示と同じで、フェードは使わない）。その下に数字・歩いた道・よく聴いた曲・ハイライト。
/// ジャケットのない曲（デモの曲など）は、いちばん上に地図を出す
private struct RecapCard: View {
    let recap: WeeklyRecap
    let snapshot: UIImage?
    let artwork: UIImage?
    /// カードの幅
    var width: CGFloat = 360

    private static let spacing: CGFloat = 12

    var body: some View {
        VStack(spacing: Self.spacing) {
            hero
            stats
            if artwork != nil { routeCard }
            if recap.topSongs.count > 1 { topSongsCard }
            highlights
        }
        .frame(width: width)
    }

    // MARK: - いちばん上

    /// いちばん聴いた曲（ジャケットがなければ、歩いた道の地図）
    private var hero: some View {
        let top = recap.topSongs.first
        return VStack(alignment: .leading, spacing: 16) {
            Text(recap.title).font(.headline)
            if let artwork {
                Image(uiImage: artwork).resizable().scaledToFill()
                    .frame(width: width - 40, height: width - 40)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
            } else {
                map(height: width - 40)
            }
            if let top {
                VStack(alignment: .leading, spacing: 4) {
                    Text(artwork == nil ? "よく聴いた曲" : "いちばん聴いた曲")
                        .font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
                    Text(top.title).font(.title2.bold()).lineLimit(2)
                    Text("\(top.artist)・\(top.count)回").font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(width: width, alignment: .leading)
        .background { backdrop }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    /// 背景: ジャケットを大きくぼかして色を強め、一様に暗くしたもの（カード全体を覆う）
    private var backdrop: some View {
        GeometryReader { proxy in
            let side = max(proxy.size.width, proxy.size.height)
            ZStack {
                Color(white: 0.12)
                if let artwork {
                    Image(uiImage: artwork).resizable().scaledToFill()
                        .frame(width: 120, height: 120)
                        .clipped()
                        .blur(radius: 12, opaque: true)
                        .saturation(1.5)
                        .scaleEffect(side * 1.3 / 120)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    Color.black.opacity(0.4)
                }
            }
        }
        .clipped()
    }

    // MARK: - 数字

    private var stats: some View {
        HStack(spacing: Self.spacing) {
            stat(value: "\(recap.songCount)", unit: "曲", label: "記録した曲", icon: "music.note", tint: .pink)
            stat(value: TimeText.distance(recap.distanceMeters), unit: nil, label: "移動した距離", icon: "figure.walk", tint: .blue)
            stat(value: "\(recap.walkDays)", unit: "日", label: "歩いた日", icon: "calendar", tint: .orange)
        }
    }

    private func stat(value: String, unit: String?, label: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.title2.bold().monospacedDigit())
                if let unit { Text(unit).font(.footnote.bold()).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(cornerRadius: 22)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 歩いた道

    private var routeCard: some View {
        ZStack(alignment: .topLeading) {
            map(height: 200, rounded: false)
            Label("歩いた道", systemImage: "map")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.black.opacity(0.5), in: Capsule())
                .foregroundStyle(.white)
                .padding(12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func map(height: CGFloat, rounded: Bool = true) -> some View {
        // 地図の画像は枠に合わせて切り取る（画像の大きさで枠が広がらないよう、重ねて描く）
        Color.white.opacity(0.08)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .overlay {
                if let snapshot {
                    Image(uiImage: snapshot).resizable().scaledToFill()
                } else {
                    ProgressView().tint(.white)
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: rounded ? 14 : 0, style: .continuous))
    }

    // MARK: - よく聴いた曲

    private var topSongsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("よく聴いた曲").font(.headline)
            ForEach(Array(recap.topSongs.enumerated()), id: \.offset) { index, song in
                HStack(spacing: 12) {
                    Text("\(index + 1)").font(.title3.bold().monospacedDigit())
                        .foregroundStyle(index == 0 ? AnyShapeStyle(.pink) : AnyShapeStyle(.secondary))
                        .frame(width: 22)
                    Artwork(url: song.artworkURL, size: 44, cornerRadius: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(song.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text("\(song.count)回").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 22)
    }

    // MARK: - ハイライト

    @ViewBuilder
    private var highlights: some View {
        let artist = recap.topArtist
        let best = recap.bestDay
        if artist != nil || best != nil {
            HStack(alignment: .top, spacing: Self.spacing) {
                if let artist {
                    highlight(icon: "music.microphone", tint: .purple, label: "いちばん聴いたアーティスト",
                              value: artist, detail: nil)
                }
                if let best {
                    highlight(icon: "figure.walk", tint: .green, label: "いちばん歩いた日",
                              value: best.day.formatted(.dateTime.month().day().weekday(.abbreviated)),
                              detail: TimeText.distance(best.meters))
                }
            }
        }
    }

    private func highlight(icon: String, tint: Color, label: String, value: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            Text(value).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .glassCard(cornerRadius: 22)
        .accessibilityElement(children: .combine)
    }
}

/// 振り返りの期間
enum RecapPeriod: CaseIterable {
    case week, month, year

    var label: String {
        switch self {
        case .week: return "週"
        case .month: return "月"
        case .year: return "年"
        }
    }

    var component: Calendar.Component {
        switch self {
        case .week: return .weekOfYear
        case .month: return .month
        case .year: return .year
        }
    }

    /// date を含む期間の始まり（週は月曜から）
    func start(of date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar.dateInterval(of: component, for: date)?.start ?? Calendar.current.startOfDay(for: date)
    }

    func end(from start: Date) -> Date {
        Calendar.current.date(byAdding: component, value: 1, to: start) ?? start
    }

    func title(_ start: Date) -> String {
        switch self {
        case .week:
            let end = Calendar.current.date(byAdding: .day, value: 6, to: start) ?? start
            return "\(start.formatted(.dateTime.month().day()))〜\(end.formatted(.dateTime.month().day()))"
        case .month:
            return start.formatted(.dateTime.year().month())
        case .year:
            return start.formatted(.dateTime.year())
        }
    }
}

/// 1つの期間（週・月・年）の集計
struct WeeklyRecap {
    struct TopSong {
        let title: String
        let artist: String
        let artworkURL: URL?
        let count: Int
        /// 共有の画像の地図の線と同じ色（`songRoutes` の色）
        var colorIndex = 0
        var trackID: String? = nil
    }

    /// よく聴いたアーティスト（写真はカタログの曲から読むので、いちばん聴いたその人の曲を持つ）
    struct TopArtist {
        let name: String
        let count: Int
        let trackID: String?
        let artworkURL: URL?
    }

    let period: RecapPeriod
    let weekStart: Date
    let songCount: Int
    let distanceMeters: Double
    let walkDays: Int
    let topSongs: [TopSong]
    let topArtist: String?
    /// よく聴いたアーティスト（多い順に3人まで）
    let topArtists: [TopArtist]
    /// 曲ごとの聴いた回数（多い順。共有の画像のジャンルを、カタログの曲から数える）
    let trackPlays: [(id: String, count: Int)]
    let bestDay: (day: Date, meters: Double)?
    let lines: [[GeoPoint]]
    /// 曲ごとの道（初めて聴いた順。共有の画像で曲ごとの色に塗る）
    let songRoutes: [WalkShareData.Song]
    /// 聴いた曲の種類の数
    var uniqueSongCount: Int { songRoutes.count }

    var isEmpty: Bool { songCount == 0 }
    var title: String { period.title(weekStart) }

    @MainActor
    init(period: RecapPeriod, start weekStart: Date, context: ModelContext) {
        self.period = period
        self.weekStart = weekStart
        let end = period.end(from: weekStart)
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= weekStart && $0.observedAt < end }))) ?? []
        songCount = plays.count
        distanceMeters = plays.compactMap(\.distanceMeters).reduce(0, +)
        let calendar = Calendar.current
        var perDay: [Date: Double] = [:]
        for play in plays { perDay[calendar.startOfDay(for: play.observedAt), default: 0] += play.distanceMeters ?? 0 }
        walkDays = perDay.count
        bestDay = perDay.max { $0.value < $1.value }.map { ($0.key, $0.value) }
        let bySong = Dictionary(grouping: plays, by: \.trackID)
        // 曲の色は、その期間に初めて聴いた順
        var seen = Set<String>()
        let order = plays.sorted { $0.observedAt < $1.observedAt }.map(\.trackID).filter { seen.insert($0).inserted }
        let colorIndex = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        songRoutes = order.compactMap { id in
            guard let group = bySong[id], let first = group.first else { return nil }
            return WalkShareData.Song(title: first.title, artist: first.artist, artworkURL: first.artworkURL,
                                      colorIndex: colorIndex[id] ?? 0, trackID: id,
                                      lines: group.flatMap { $0.route?.polylines ?? [] }.filter { $0.count >= 2 })
        }
        topSongs = bySong.values.sorted { $0.count > $1.count || ($0.count == $1.count && ($0.first?.observedAt ?? .distantPast) > ($1.first?.observedAt ?? .distantPast)) }
            .prefix(5)
            .compactMap { group in
                group.first.map { TopSong(title: $0.title, artist: $0.artist, artworkURL: $0.artworkURL, count: group.count,
                                          colorIndex: colorIndex[$0.trackID] ?? 0, trackID: $0.trackID) }
            }
        let byArtist = Dictionary(grouping: plays, by: \.artist).sorted { $0.value.count > $1.value.count }
        topArtist = byArtist.first?.key
        topArtists = byArtist.prefix(3).map { name, group in
            let song = Dictionary(grouping: group, by: \.trackID).max { $0.value.count < $1.value.count }?.value.first
            return TopArtist(name: name, count: group.count, trackID: song?.trackID, artworkURL: song?.artworkURL)
        }
        trackPlays = bySong.map { ($0.key, $0.value.count) }.sorted { $0.count > $1.count }
        lines = songRoutes.flatMap(\.lines)
    }

    /// 歩いた道を描いた地図の画像
    func mapSnapshot(size: CGSize, color: UIColor) async -> UIImage? {
        await RouteSnapshot.image(lines: lines.map { RouteSnapshot.Line(points: $0, color: color) }, size: size, dark: true)
    }
}
