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

/// 設定から開く「外部に送る情報」
struct ExternalServicesView: View {
    private struct Service: Identifiable {
        let name: String
        let sends: String
        let purpose: String
        var id: String { name }
    }

    private var services: [Service] {
        Self.allServices.filter { $0.name != Self.petitLyricsName || LyricsSettings.isPetitLyricsAvailable }
    }

    private static let petitLyricsName = "プチリリ（非公式）"

    private static let allServices = [
        Service(name: "Apple Music", sends: "曲・アルバム・アーティストの ID、検索の言葉",
                purpose: "曲の情報・ジャケット・歌詞を読む。アプリの中で曲を再生する"),
        Service(name: "Appleの地図サービス", sends: "ルートの区切りの地点の座標",
                purpose: "ルートを道に沿うように補正する"),
        Service(name: "OpenStreetMap（Overpass API）", sends: "電車らしい区間を囲む範囲の座標",
                purpose: "線路を調べて、電車の区間を線路に合わせる。線路のデータは © OpenStreetMap contributors"),
        Service(name: "LRCLIB（lrclib.net）", sends: "曲名・アーティスト名・曲の長さ",
                purpose: "時刻付きの歌詞を探す"),
        Service(name: petitLyricsName, sends: "曲名・アーティスト名",
                purpose: "LRCLIBで見つからない曲の歌詞を探す。規約上は認められていない使い方で、予告なく使えなくなることがあります"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(services) { service in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(service.name).font(.subheadline.weight(.semibold))
                        Label(service.sends, systemImage: "arrow.up.circle")
                            .font(.footnote)
                        Text(service.purpose)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            } footer: {
                Text("歩いたルートと再生の記録は、このiPhoneの中だけに保存します。設定で補正や歌詞をオフにすると、その送信もしません。")
            }
        }
        .navigationTitle("外部に送る情報")
        .navigationBarTitleDisplayMode(.inline)
    }
}
