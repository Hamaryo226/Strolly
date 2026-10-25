import SwiftUI

/// 記録のしかたの説明（イントロと設定で共通）。「補って記録する場面」と「記録できない場面」
enum RecordingLimits {
    struct Item: Identifiable {
        let symbol: String
        let title: String
        let detail: String
        var id: String { title }
    }

    /// うまく位置が取れなくても、補って記録する場面
    static let supplemented: [Item] = [
        Item(symbol: "tram.fill", title: "電車・地下鉄",
             detail: "線路に沿うように補正します。GPSが届かない地下鉄の区間も、線路でつなぎます。"),
        Item(symbol: "antenna.radiowaves.left.and.right.slash", title: "通信が切れたとき",
             detail: "再生の様子はiPhoneの中で読むので、圏外でも記録します。ルートの補正は、つながってから行います。"),
    ]

    /// 記録できない場面
    static let unsupported: [Item] = [
        Item(symbol: "building.2", title: "建物の中・地下街",
             detail: "位置が届かないので、どこを通ったかは分かりません。前後の地点とかかった時間から、いちばんありそうな道でつなぎ「一部位置不明」と表示します。"),
        Item(symbol: "xmark.app", title: "アプリが終了していたとき",
             detail: "止まっていた間に聴いた曲は記録できません。位置情報を「常に」にしておくと、移動したときにiOSがアプリを起こして記録を再開します。"),
        Item(symbol: "airplane", title: "飛行機",
             detail: "機内の移動は記録しません。機内で聴いた曲のルートは残りません。"),
        Item(symbol: "forward.end", title: "スキップ・大きなシーク",
             detail: "最初から最後まで聴いていないので記録しません。一時停止や数秒のシークは大丈夫です。"),
    ]
}

/// 説明の1行（記号・見出し・説明）
struct LimitRow: View {
    let item: RecordingLimits.Item
    var tint: Color = .accentColor

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: item.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.subheadline.weight(.semibold))
                Text(item.detail).font(.footnote).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 設定から開く「記録できる場面・できない場面」
struct RecordingLimitsView: View {
    var body: some View {
        List {
            Section {
                ForEach(RecordingLimits.supplemented) { LimitRow(item: $0, tint: .teal) }
            } header: {
                Text("補って記録する")
            }
            Section {
                ForEach(RecordingLimits.unsupported) { LimitRow(item: $0, tint: .orange) }
            } header: {
                Text("記録できない")
            } footer: {
                Text("iPhoneは、アプリが自分で記録しなかった過去の位置を読めません。位置が届かない場所や時間のルートは、あとから正確に戻すことができません。")
            }
        }
        .navigationTitle("記録できる場面")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 設定から開く「外部に送る情報」。
/// 上に「記録はこのiPhoneの中だけ」、次に iPhone の中だけで行うこと、最後に送り先ごとの「渡すもの」と「使いみち」と、
/// 今それを使っているか（設定でオフにできるものはその状態）
struct ExternalServicesView: View {
    @AppStorage(LyricsSettings.key) private var showsLyrics = true
    @AppStorage(LyricsSettings.lrclibKey) private var usesLRCLIB = true

    private struct Service: Identifiable {
        let name: String
        let symbol: String
        let tint: Color
        let status: String
        let sends: String
        let purpose: String
        var id: String { name }
    }

    private var services: [Service] {
        var list = [
            Service(name: "Apple Music", symbol: "music.note", tint: .pink, status: "常に",
                    sends: "曲・アルバム・アーティストの ID、検索の言葉",
                    purpose: "曲の情報・ジャケット・歌詞を読む。アプリの中で曲を再生する"),
            Service(name: "Appleの地図サービス", symbol: "map.fill", tint: .blue, status: "常に",
                    sends: "ルートの区切りの地点、場所の名前を調べる地点、地図に表示している範囲",
                    purpose: "ルートを道に合わせる。「渋谷区」などの場所の名前を付ける。地図を表示する"),
            Service(name: "LRCLIB（lrclib.net）", symbol: "quote.bubble.fill", tint: .purple,
                    status: showsLyrics && usesLRCLIB ? "オン" : "オフ",
                    sends: "曲名・アーティスト名・曲の長さ",
                    purpose: "Apple Musicに歌詞がない曲の、時刻付きの歌詞を探す"),
        ]
        if LyricsSettings.isPetitLyricsAvailable {
            list.append(Service(name: "プチリリ（非公式）", symbol: "hammer.fill", tint: .gray, status: "開発用",
                                sends: "曲名・アーティスト名",
                                purpose: "LRCLIBで見つからない曲の歌詞を探す。テスト用のビルドだけで使います"))
        }
        return list
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 44))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.green)
                    Text("記録はこのiPhoneの中だけ")
                        .font(.title3.bold())
                    Text("歩いたルート・聴いた曲の記録・位置の履歴は、どこにも送りません。開発者のサーバーはなく、使い方の集計もしていません。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section {
                SettingLabel("電車の区間を線路に合わせる", symbol: "tram.fill", tint: .teal)
                SettingLabel("振り返り・濃淡の地図", symbol: "sparkles", tint: .orange)
                SettingLabel("前に曲を聴いた場所の通知", symbol: "mappin.and.ellipse", tint: .orange)
                SettingLabel("散歩中に撮った写真", symbol: "photo.on.rectangle", tint: .indigo)
            } header: {
                Text("iPhoneの中だけで行うこと")
            } footer: {
                Text("線路は、アプリに入れた日本の鉄道のデータを使います（出典：国土数値情報（鉄道データ）（国土交通省）を加工して作成）。")
            }

            Section {
                ForEach(services) { service in
                    VStack(alignment: .leading, spacing: 10) {
                        SettingLabel(service.name, symbol: service.symbol, tint: service.tint) {
                            Text(service.status).font(.subheadline)
                        }
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                            GridRow {
                                Text("渡すもの").foregroundStyle(.secondary)
                                Text(service.sends)
                            }
                            GridRow {
                                Text("使いみち").foregroundStyle(.secondary)
                                Text(service.purpose)
                            }
                        }
                        .font(.footnote)
                        .padding(.leading, 40)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("送り先")
            } footer: {
                Text("どの送り先にも、通信のしくみ上 IP アドレスは伝わります。LRCLIBは、設定の「歌詞」でオフにできます。ルートの補正は「記録とルート」でオフにできます。")
            }
        }
        .navigationTitle("外部に送る情報")
        .navigationBarTitleDisplayMode(.inline)
    }
}
