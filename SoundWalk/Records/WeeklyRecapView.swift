import MapKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// 振り返り（週・月・年）。その間に歩いた地図・曲数・距離・歩いた日数・よく聴いた曲とアーティスト・いちばん歩いた日を1枚にまとめ、
/// 画像にして共有できる（Apple Music Replay の、場所つきの版）。左右の矢印で前の週・月・年も見られる
struct WeeklyRecapView: View {
    @Environment(\.modelContext) private var context
    @State private var period = RecapPeriod.week
    @State private var weekStart = RecapPeriod.week.start(of: Date())
    @State private var recap: WeeklyRecap?
    @State private var snapshot: UIImage?
    /// いちばん聴いた曲のジャケット（共有の画像にも描くので、先に読んでおく）
    @State private var artwork: UIImage?
    @State private var shareImage: Image?
    /// 画面の幅（カードの幅を合わせる）
    @State private var cardSpace: CGFloat = 392

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("期間", selection: $period) {
                    ForEach(RecapPeriod.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                weekPicker
                if let recap, !recap.isEmpty {
                    RecapCard(recap: recap, snapshot: snapshot, artwork: artwork, width: min(cardSpace - 32, 360))
                    if let shareImage {
                        ShareLink(item: shareImage, preview: SharePreview(recap.title, image: shareImage)) {
                            Label("画像で共有", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .padding(.horizontal, 16)
                    }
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
        .navigationTitle("振り返り")
        .navigationBarTitleDisplayMode(.inline)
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
        shareImage = nil
        guard !recap.isEmpty else { return }
        artwork = nil
        if let url = recap.topSongs.first?.artworkURL {
            artwork = await ArtworkCache.shared.image(url, pixels: 1080)
        }
        // ジャケットがあれば地図は下に小さく、なければ上に大きく（正方形）
        let mapSize = artwork == nil ? CGSize(width: 360, height: 360) : CGSize(width: 320, height: 180)
        snapshot = await recap.mapSnapshot(size: mapSize, color: UIColor(red: 1, green: 0.4, blue: 0.5, alpha: 1))
        // 共有する画像（画面と同じカードを、3倍の細かさで）
        let renderer = ImageRenderer(content: RecapCard(recap: recap, snapshot: snapshot, artwork: artwork))
        renderer.scale = 3
        if let image = renderer.uiImage { shareImage = Image(uiImage: image) }
    }
}

/// 振り返りのカード（画面と共有の画像で同じもの）。プレイヤーの没入表示と同じ作り:
/// いちばん聴いた曲のジャケットを上に端まで大きく出し、背景はそのジャケットを大きくぼかして一様に暗くしたもの。
/// フェード（グラデーション）は使わない。文字は暗い板に載せる。ジャケットのない曲（デモの曲など）は、地図を上に出す
private struct RecapCard: View {
    let recap: WeeklyRecap
    let snapshot: UIImage?
    let artwork: UIImage?
    /// カードの幅（共有の画像は360。画面では画面の幅に合わせる）
    var width: CGFloat = 360

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            hero
            VStack(alignment: .leading, spacing: 14) {
                if artwork != nil { map(height: 180) }
                HStack(spacing: 8) {
                    stat("\(recap.songCount)", "曲")
                    stat(TimeText.distance(recap.distanceMeters), "歩いた距離")
                    stat("\(recap.walkDays)日", "歩いた日")
                }
                if !recap.topSongs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("よく聴いた曲").font(.subheadline.bold()).foregroundStyle(.white.opacity(0.6))
                        ForEach(Array(recap.topSongs.enumerated()), id: \.offset) { index, song in
                            HStack(spacing: 10) {
                                Text("\(index + 1)").font(.headline.monospacedDigit())
                                    .foregroundStyle(.white.opacity(index == 0 ? 1 : 0.5))
                                    .frame(width: 18)
                                Artwork(url: song.artworkURL, size: 36, cornerRadius: 5)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(song.artist).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                                }
                                Spacer()
                                Text("\(song.count)回").font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                            }
                            .foregroundStyle(.white)
                        }
                    }
                }
                if let artist = recap.topArtist {
                    Label("いちばん聴いたアーティスト: \(artist)", systemImage: "music.microphone")
                        .font(.subheadline).foregroundStyle(.white)
                }
                if let best = recap.bestDay {
                    Label("いちばん歩いた日: \(best.day.formatted(.dateTime.month().day().weekday(.abbreviated)))・\(TimeText.distance(best.meters))",
                          systemImage: "figure.walk")
                        .font(.subheadline).foregroundStyle(.white)
                }
            }
            .padding(20)
        }
        .frame(width: width)
        .background { backdrop }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    /// 上の大きな絵（ジャケット。なければ地図）と、その上の暗い板に載せた期間。
    /// 地図のときは、左下の「マップ」の表記を隠さないよう、板を上に置く
    private var hero: some View {
        ZStack(alignment: artwork == nil ? .topLeading : .bottomLeading) {
            if let artwork {
                Image(uiImage: artwork).resizable().scaledToFill()
                    .frame(width: width, height: width)
                    .clipped()
            } else {
                map(height: width, rounded: false)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("FOOTNOTE").font(.caption2.weight(.heavy)).tracking(1.5).foregroundStyle(.white.opacity(0.75))
                Text(recap.title).font(.title2.bold()).foregroundStyle(.white)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(16)
        }
        .frame(width: width, height: width)
    }

    private func map(height: CGFloat, rounded: Bool = true) -> some View {
        ZStack {
            Color.white.opacity(0.08)
            if let snapshot {
                Image(uiImage: snapshot).resizable().scaledToFill()
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: rounded ? 16 : 0, style: .continuous))
    }

    /// 背景: ジャケットを大きくぼかして色を強め、一様に暗くしたもの（没入表示の背景と同じ。下ほど暗くするフェードはしない）
    private var backdrop: some View {
        ZStack {
            Color(white: 0.12)
            if let artwork {
                Image(uiImage: artwork).resizable().scaledToFill()
                    .frame(width: 120, height: 120)
                    .clipped()
                    .blur(radius: 12, opaque: true)
                    .saturation(1.5)
                    .scaleEffect(6)
                Color.black.opacity(0.45)
            }
        }
        .clipped()
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption2).foregroundStyle(.white.opacity(0.6))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
    }

    let period: RecapPeriod
    let weekStart: Date
    let songCount: Int
    let distanceMeters: Double
    let walkDays: Int
    let topSongs: [TopSong]
    let topArtist: String?
    let bestDay: (day: Date, meters: Double)?
    let lines: [[GeoPoint]]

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
        topSongs = bySong.values.sorted { $0.count > $1.count || ($0.count == $1.count && ($0.first?.observedAt ?? .distantPast) > ($1.first?.observedAt ?? .distantPast)) }
            .prefix(5)
            .compactMap { group in
                group.first.map { TopSong(title: $0.title, artist: $0.artist, artworkURL: $0.artworkURL, count: group.count) }
            }
        topArtist = Dictionary(grouping: plays, by: \.artist).max { $0.value.count < $1.value.count }?.key
        lines = plays.flatMap { $0.route?.polylines ?? [] }.filter { $0.count >= 2 }
    }

    /// 歩いた道を描いた地図の画像
    func mapSnapshot(size: CGSize, color: UIColor) async -> UIImage? {
        await RouteSnapshot.image(lines: lines.map { RouteSnapshot.Line(points: $0, color: color) }, size: size, dark: true)
    }
}
