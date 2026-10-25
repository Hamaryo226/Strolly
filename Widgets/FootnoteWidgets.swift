import AppIntents
import SwiftUI
import WidgetKit

/// ホーム画面・ロック画面のウィジェット（今日記録した曲数・歩いた距離・今の曲。ホーム画面の中くらいの大きさは再生・一時停止のボタン付き）
@main
struct FootnoteWidgetBundle: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        WalkLiveActivity()
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetData.kind, provider: TodayProvider()) { entry in
            TodayWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [Color(red: 0.98, green: 0.36, blue: 0.42), Color(red: 0.78, green: 0.20, blue: 0.40)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
        }
        .configurationDisplayName("今日の Footnote")
        .description("今日記録した曲と歩いた距離、今の曲を出します")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct TodayEntry: TimelineEntry {
    let date: Date
    let data: WidgetData
}

struct TodayProvider: TimelineProvider {
    func placeholder(in context: Context) -> TodayEntry { TodayEntry(date: Date(), data: .placeholder) }

    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) {
        completion(TodayEntry(date: Date(), data: context.isPreview ? .placeholder : (WidgetData.load() ?? .placeholder)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        let data = WidgetData.load()?.forToday
            ?? WidgetData(updatedAt: Date(), todaySongs: 0, todayMeters: 0, title: nil, artist: nil, isPlaying: false)
        // 日付が変わったら 0 に戻すため、次の日の始まりにも描き直す
        let tomorrow = Calendar.current.startOfDay(for: Date().addingTimeInterval(86_400))
        completion(Timeline(entries: [TodayEntry(date: Date(), data: data)], policy: .after(tomorrow)))
    }
}

struct TodayWidgetView: View {
    let entry: TodayEntry
    @Environment(\.widgetFamily) private var family

    private var data: WidgetData { entry.data }
    private var distance: String {
        data.todayMeters >= 1000 ? String(format: "%.1fkm", data.todayMeters / 1000) : "\(Int(data.todayMeters))m"
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Text("\(data.todaySongs)曲・\(distance)")
        case .accessoryCircular:
            VStack(spacing: 0) {
                Image(systemName: "figure.walk")
                Text(distance).font(.caption2.bold()).minimumScaleFactor(0.6)
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label("今日 \(data.todaySongs)曲・\(distance)", systemImage: "figure.walk")
                    .font(.headline)
                if let title = data.title {
                    Text(title).font(.caption).lineLimit(1)
                }
            }
        case .systemMedium:
            HStack(spacing: 14) {
                artwork(size: 96)
                VStack(alignment: .leading, spacing: 6) {
                    stats
                    Spacer(minLength: 0)
                    nowPlaying
                }
                Spacer(minLength: 0)
                if data.title != nil {
                    Button(intent: ToggleInAppPlaybackIntent()) {
                        Image(systemName: data.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.22), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(.white)
        default:
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    artwork(size: 44)
                    Spacer()
                    Image(systemName: "figure.walk").font(.headline)
                }
                Spacer(minLength: 0)
                stats
                nowPlaying
            }
            .foregroundStyle(.white)
        }
    }

    private var stats: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("今日").font(.caption2.bold()).opacity(0.8)
            Text("\(data.todaySongs)曲・\(distance)").font(.headline).minimumScaleFactor(0.7).lineLimit(1)
        }
    }

    @ViewBuilder
    private var nowPlaying: some View {
        if let title = data.title {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.caption.weight(.semibold)).lineLimit(1)
                if let artist = data.artist { Text(artist).font(.caption2).opacity(0.8).lineLimit(1) }
            }
        } else {
            Text("曲を聴きながら歩きましょう").font(.caption2).opacity(0.85)
        }
    }

    @ViewBuilder
    private func artwork(size: CGFloat) -> some View {
        if let file = data.artworkFile, let url = WidgetData.folder?.appendingPathComponent(file),
           let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.12, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: size * 0.12, style: .continuous)
                .fill(.white.opacity(0.2))
                .frame(width: size, height: size)
                .overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.8)))
        }
    }
}
