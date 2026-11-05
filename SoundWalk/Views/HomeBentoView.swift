import MapKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// ホーム。アプリの今の様子を、大きさの違うタイルを組み合わせた並び（弁当グリッド）で手短に見せる:
/// - 再生中の曲（タップでプレイヤー）
/// - 今日の足跡の小さな地図（タップで地図のページ）・今日記録した曲数・移動した距離
/// - 最近記録した曲（タップで記録の一覧）
/// - 今週いちばん聴いたアーティスト（写真を背景に。タップでリスニング分析のページ）・
///   Apple Music（最近聴いた曲のジャケットを並べた背景。タップで Apple Music のページ）
struct HomeBentoView: View {
    var onOpenPlayer: () -> Void = {}
    var onChatComposerVisibilityChange: (Bool) -> Void = { _ in }
    var onAgentReturn: () -> Void = {}

    @Environment(AppModel.self) private var model
    @Environment(\.showAppPage) private var showAppPage
    @Environment(\.zoomToAppPage) private var zoomToAppPage
    /// 今週いちばん聴いたアーティストの写真を探し終えた結果（url が nil なら写真がなかった）
    @State private var topArtistPhoto: (name: String, url: URL?)?
    /// 探し終えた写真。ホームを出し直しても、ジャケットから写真へ変わり直さないように覚えておく
    private static var artistPhotos: [String: URL?] = [:]
    /// リスニング分析のページを開いているか
    @Remembered("stats") private var showsStats = false
    /// 点くんと話すページを開いているか
    @Remembered("agent") private var showsAgent = false
    /// 点くんを押したときに少し跳ねる（話せない端末で、押した手応えを出す）
    @State private var agentHops = 0
    /// 点くんの提案を出すシート（点くんと話すページのない iOS 26 より前）
    @State private var shownProposal: TenkunMemory.Message?
    /// タップしたタイルの枠（画面全体の座標）。移る先のページをここから広げる。
    /// スクロールのたびに変わるので、画面の描き直しを起こさない入れ物に覚えておく（`@State` の値に入れると、
    /// 送っている間ずっとホーム全体を描き直し、地図の線や記録の集計も毎回作り直して重くなる）
    @State private var tileFrames = TileFrames()
    @Environment(\.modelContext) private var modelContext
    /// 最近記録し終えた曲（新しい順。この1週間の曲と、新しい200曲の多い方）。
    /// `@Query` だと歩いている間の保存のたびに全部を読み直して重いので、開いたときと記録が変わったとき（`RecordChanges`）だけ読む
    @State private var loadedPlays: [TrackPlayRecord] = []
    /// 読んだときの、記録を消した回数（`RecordChanges.deletions`）
    @State private var loadedDeletions = 0
    /// 前面に戻ったとき・ホームに戻ったときに、プレイヤーから直に読んだ今の曲。
    /// 記録の側の今の曲（2秒ごとに読む）が追いつくまで、前の曲の代わりにこれを出す
    @State private var freshTrack: TrackInfo?
    @Environment(\.scenePhase) private var scenePhase
    /// iPhone Duo を開いたとき（内側の大きな画面）・iPad の幅。タイルを大きくし、横に広がりすぎないようにする
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var isWide: Bool { horizontalSizeClass == .regular }
    /// 画面の大きさ（広い画面が縦長か横長か）
    @State private var pageSize: CGSize = .zero

    private static let spacing: CGFloat = 12
    private static let corner: CGFloat = 22

    private var coordinator: RecordingCoordinator { model.coordinator }
    /// 再生中のタイルに出す曲。記録の側がまだ前の曲なら、プレイヤーから直に読んだ曲（前の曲が一瞬出ないように）
    private var shownTrack: TrackInfo? {
        let now = coordinator.nowPlaying
        return freshTrack.flatMap { fresh in now.map { $0.track.id == fresh.id ? $0.track : fresh } } ?? now?.track
    }

    /// プレイヤーから今の曲を直に読む。記録の側がもう同じ曲なら持たない（持つと、次の曲へ進んだときに残る）
    private func readFreshTrack() {
        let fresh = model.currentTrackPreview()
        freshTrack = fresh?.id == coordinator.nowPlaying?.track.id ? nil : fresh
    }

    /// 読んだ記録。ほかの画面で記録を消したあとは、読み直すまで空（消えた記録に触らない）
    private var plays: [TrackPlayRecord] {
        loadedDeletions == RecordChanges.shared.deletions ? loadedPlays : []
    }
    private var today: [TrackPlayRecord] {
        let start = Calendar.current.startOfDay(for: Date())
        return plays.prefix { $0.observedAt >= start }.map { $0 }
    }

    var body: some View {
        ScrollView {
            Group {
                if isWide && pageSize.width > pageSize.height {
                    // 広い横長の画面（iPhone Duo を開いて横にしたとき）: 2列に並べて、1画面に収める
                    VStack(spacing: Self.spacing) {
                        header
                        agentTile
                        HStack(alignment: .top, spacing: Self.spacing) {
                            VStack(spacing: Self.spacing) {
                                nowPlayingTile
                                mapRow.frame(height: 300)
                            }
                            VStack(spacing: Self.spacing) {
                                recentTile
                                pickRow.frame(height: 260)
                            }
                        }
                    }
                    .frame(maxWidth: 1200)
                } else {
                    VStack(spacing: Self.spacing) {
                        header
                        agentTile
                        nowPlayingTile
                        mapRow.frame(height: isWide ? 320 : 240)
                        recentTile
                        // ミュージックアプリの「あなたへのピックアップ」のカードのように縦長に
                        pickRow.frame(height: isWide ? 300 : 230)
                    }
                    // 広い縦長の画面（iPhone Duo を開いたとき）では、横に伸びすぎないようにする
                    .frame(maxWidth: isWide ? 960 : .infinity)
                }
            }
            .padding(.horizontal, isWide ? 24 : 16)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
        .background(Color(uiColor: .systemGroupedBackground))
        // 見出しと設定のボタンは中身の先頭に置き、ページと一緒に送る（上のバーは出さない）。
        // 画面名は、移った先の戻るボタンの名前のために残す
        .navigationTitle("ホーム")
        // 上のバーは隠していても、大きな見出しのままだと、下に引いたときに見えない見出しの分（約53pt）だけ
        // 戻りが途中で止まり、あとから跳ねて戻る。小さな見出しにして、引いた分だけまっすぐ戻す
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: RecordChanges.shared.version) { loadPlays() }
        .scopedDestination(isPresented: $showsStats, "stats") { ListeningStatsView(onOpenPlayer: onOpenPlayer) }
        .onChange(of: showsAgent, initial: true) { wasShown, shown in
            if wasShown && !shown { onAgentReturn() }
            onChatComposerVisibilityChange(shown)
        }
        .scopedDestination(isPresented: $showsAgent, "agent") {
            if #available(iOS 26.0, *) {
                TenkunChatView(onOpenPlayer: onOpenPlayer, onComposerVisibilityChange: onChatComposerVisibilityChange)
            }
        }
    }

    /// ページの先頭: 見出しと、設定と再生履歴のボタン（地図の画面から移した）。ページと一緒に送られる
    private var header: some View {
        HStack(alignment: .center) {
            PageHeading("ホーム")
            NavigationLink {
                HistoryView()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 44, height: 44)
                    .glassCircle()
            }
            .accessibilityLabel("設定と再生履歴")
        }
        .padding(.top, 8)
        .padding(.bottom, -4)
    }

    /// この1週間の曲と、新しい200曲を読み、多い方を使う（どちらも新しい順なので、多い方がもう一方を含む）
    private func loadPlays() {
        let processed = TrackPlayStatus.processed.rawValue
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        let week = (try? modelContext.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= weekAgo },
            sortBy: [SortDescriptor(\.observedAt, order: .reverse)]))) ?? []
        var recentDescriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.statusRaw == processed },
                                                                sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        recentDescriptor.fetchLimit = 200
        let recent = (try? modelContext.fetch(recentDescriptor)) ?? []
        loadedPlays = week.count >= recent.count ? week : recent
        loadedDeletions = RecordChanges.shared.deletions
    }

    // MARK: - タイル

    /// 点くん（アイコンのキャラクター）のひとこと。今の様子に合わせて話す。
    /// タップすると点くんと話すページへ（Apple Intelligence が使えない iOS 26 より前は、跳ねるだけ）
    private var agentTile: some View {
        let top = topArtist
        let remark = TenkunRemarks.remark(for: .init(
            isRecording: coordinator.isRecording,
            isPausedAtHome: model.recordingBlocker == nil && coordinator.isRecording && coordinator.isPausedAtHome,
            playingTitle: coordinator.nowPlaying?.isPlaying == true ? shownTrack?.title : nil,
            playingArtist: coordinator.nowPlaying?.isPlaying == true ? shownTrack?.artist : nil,
            todayCount: today.count,
            todayMeters: today.compactMap(\.distanceMeters).reduce(0, +),
            topArtist: top.map { ($0.name, $0.count) },
            hasRecords: !plays.isEmpty))
        let canChat: Bool = if #available(iOS 26.0, *) { true } else { false }
        // まだ見ていない提案（季節のプレイリストなど）があれば、それを先に話す
        let proposal = TenkunMemory.shared.unseenProposal
        let text = proposal?.text ?? remark.text
        return Button {
            if canChat {
                showsAgent = true
            } else if let proposal {
                shownProposal = proposal
            } else {
                agentHops += 1
            }
        } label: {
            // 点くんが左にいて、右の吹き出しで話す（吹き出しの角が点くんを指す）
            HStack(spacing: 2) {
                TenkunFace(mood: proposal != nil ? .smile : remark.mood == .talking ? .smile : remark.mood)
                    .frame(width: 66, height: 66)
                    .keyframeAnimator(initialValue: 0.0, trigger: agentHops) { face, y in
                        face.offset(y: y)
                    } keyframes: { _ in
                        SpringKeyframe(-8, duration: 0.15)
                        SpringKeyframe(0, duration: 0.35, spring: .bouncy)
                    }
                VStack(alignment: .leading, spacing: 8) {
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .contentTransition(.opacity)
                    // 提案したプレイリストの、はじめの数曲のジャケット
                    if let playlist = proposal?.playlist {
                        HStack(spacing: -8) {
                            ForEach(playlist.tracks.prefix(5), id: \.id) { track in
                                Artwork(url: track.artworkURL, size: 30, cornerRadius: 6)
                                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.background, lineWidth: 1.5) }
                            }
                            Text("\(playlist.title)・\(playlist.tracks.count)曲")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.pink)
                                .padding(.leading, 16)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.easeInOut(duration: 0.25), value: text)
                .padding(.leading, SpeechBubble.tail + 12)
                .padding(.trailing, 14)
                .padding(.vertical, 12)
                .speechBubble()
            }
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("点くん。\(text)")
        .accessibilityHint(canChat ? "点くんと話すページへ" : proposal != nil ? "提案したプレイリストを見る" : "")
        .sheet(item: $shownProposal) { proposal in
            // 保存したあとの様子も出すよう、残っている方を読む
            if let playlist = TenkunMemory.shared.messages.first(where: { $0.id == proposal.id })?.playlist ?? proposal.playlist {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .top, spacing: 10) {
                                TenkunFace().frame(width: 44)
                                Text(proposal.text)
                            }
                            TenkunPlaylistCard(messageID: proposal.id, proposal: playlist)
                        }
                        .padding(16)
                    }
                    .navigationTitle("点くん")
                    .navigationBarTitleDisplayMode(.inline)
                }
                .presentationDetents([.medium, .large])
                .onAppear { TenkunMemory.shared.markProposalSeen() }
            }
        }
    }

    /// 今日の地図と、今日の数字（曲数・移動した距離）
    private var mapRow: some View {
        HStack(spacing: Self.spacing) {
            mapTile
            VStack(spacing: Self.spacing) {
                statTile(value: "\(today.count)", unit: "曲", label: "今日記録した曲",
                         symbol: "music.note.list", tint: .pink)
                statTile(value: distanceText.value, unit: distanceText.unit, label: "曲を聴きながら移動した距離",
                         symbol: "figure.walk", tint: .blue)
            }
            // 広い画面では地図を広く取り、数字のタイルは決まった幅に
            .frame(width: isWide ? 240 : nil)
        }
    }

    /// 今週よく聴いたアーティストと Apple Music
    private var pickRow: some View {
        HStack(spacing: Self.spacing) {
            topArtistTile
            appleMusicTile
        }
    }

    /// 再生中の曲（大きく、ジャケットの上に）
    private var nowPlayingTile: some View {
        let now = coordinator.nowPlaying
        let track = shownTrack
        return Button {
            if now != nil { onOpenPlayer() } else { showAppPage?(.music) }
        } label: {
            HStack(spacing: 16) {
                Artwork(url: track?.artworkURL, size: 116, cornerRadius: 12)
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if let now {
                            NowPlayingIndicator(isPlaying: now.isPlaying, color: .pink, height: 11)
                        }
                        Text(now == nil ? "再生していません" : (now?.isPlaying == true ? "再生中" : "一時停止中"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.pink)
                    }
                    Text(track?.title ?? "曲を流して歩きましょう")
                        .font(.title3.bold())
                        .lineLimit(2)
                    Text(track?.artist ?? "Apple Musicで曲を探す")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(height: 144)
            .tile()
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityHint(now == nil ? "Apple Musicのページへ" : "プレイヤーを開く")
        .onAppear { readFreshTrack() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { readFreshTrack() }
        }
        // 記録の側の曲が変わったら、直に読んだ曲はもう古い（追いついた・さらに次の曲へ進んだ、のどちらでも）。
        // 同じ曲のときだけ消すと、読んだあとに次の曲へ進んだとき、前に読んだ曲が出たままになる
        .onChange(of: now?.track.id) { freshTrack = nil }
    }

    /// 今日の足跡の小さな地図（触っても動かない。タップで地図のページへ）
    private var mapTile: some View {
        Button { open(.map, from: "map") } label: {
            ZStack(alignment: .topLeading) {
                Map(initialPosition: .userLocation(fallback: .automatic), interactionModes: []) {
                    UserAnnotation()
                    ForEach(coordinator.displayTrail.indices, id: \.self) { index in
                        MapPolyline(coordinates: coordinator.displayTrail[index])
                            .stroke(.blue, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    }
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .allowsHitTesting(false)
                // 地図の部品がタップを先に取ってしまうので、上に透明な面を重ねてボタンで受ける
                Color.white.opacity(0.001)
                Label("今日の地図", systemImage: "map.fill")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .padding(10)
            }
            .cardShape(Self.corner)
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityLabel("今日の地図")
        .accessibilityHint("地図のページへ")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tileFrames.frames["map"] = $0 }
    }

    private func statTile(value: String, unit: String, label: String, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(tint)
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(.title, design: .rounded).weight(.bold))
                    .contentTransition(.numericText())
                Text(unit)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .tile()
        .accessibilityElement(children: .combine)
    }

    /// 最近記録した曲（ジャケットを横に並べる）
    private var recentTile: some View {
        NavigationLink { RecordsView() } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("最近記録した曲")
                        .font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                if plays.isEmpty {
                    Text("最初から最後まで聴いた曲が、歩いた道と一緒にここに並びます。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                } else {
                    // 入るだけ並べる（同じアルバムが続いた所は点の分だけ幅が要るので、並べる数を減らしながら合わせる）
                    let runs = AlbumRun.runs(of: Array(plays.prefix(12)), limit: 5)
                    ViewThatFits(in: .horizontal) {
                        ForEach((1...max(runs.count, 1)).reversed(), id: \.self) { count in
                            recentRow(Array(runs.prefix(count)))
                        }
                    }
                }
            }
            .padding(14)
            .tile()
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityHint("記録の一覧へ")
    }

    /// 最近記録した曲の1列。同じアルバムの曲が続いた所は、ジャケットを1つにまとめ、次のジャケットとの間に
    /// まとめた曲の数だけ点を並べる（3つまで）
    private func recentRow(_ runs: [AlbumRun]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(runs) { run in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Artwork(url: run.first.artworkURL, size: 58, cornerRadius: 8)
                        Text(run.first.observedAt, format: .dateTime.hour().minute())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if run.count > 1 {
                        HStack(spacing: 4) {
                            ForEach(0..<min(run.count - 1, 3), id: \.self) { _ in
                                Circle().frame(width: 5, height: 5)
                            }
                        }
                        .foregroundStyle(.tertiary)
                        // ジャケットの高さの真ん中に
                        .frame(height: 58)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(run.count > 1
                    ? "\(run.first.title)ほか\(run.count - 1)曲、\(run.first.album ?? run.first.artist)"
                    : "\(run.first.title)、\(run.first.artist)")
            }
            Spacer(minLength: 0)
        }
    }

    /// 今週いちばん聴いたアーティスト。ミュージックアプリの「あなたへのピックアップ」のアルバムのカードと同じく、
    /// 写真をカードいっぱいに敷き、下の方は写真をぼかしながら写真の色へ溶かして、その上に小さな見出し・太い名前・曲数を置く。
    /// 写真が読めなければ、そのアーティストの曲のジャケット（探している間は色の面だけにして、ジャケットから写真へ変わらないようにする）。タップすると、記録から集計したリスニング分析のページへ
    private var topArtistTile: some View {
        let top = topArtist
        return Button {
            showsStats = true
        } label: {
            ZStack(alignment: .bottomLeading) {
                PhotoCardBackground(url: topArtistBackground(top), fallback: [.orange, .pink])
                VStack(alignment: .leading, spacing: 2) {
                    Text("今週よく聴いたアーティスト")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.6))
                    Text(top?.name ?? "まだありません")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    if let top {
                        Text("\(top.count)曲")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cardShape(Self.corner)
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("リスニング分析のページへ")
        .task(id: top?.name) { await loadTopArtist(top) }
    }

    /// Apple Music のページへ。ミュージックアプリの「New Music」のカードと同じく、ぼけたピンクの面に、
    /// 真ん中に白い Apple Music のロゴ、下に最近聴いたアーティストを並べる
    private var appleMusicTile: some View {
        // 下のタブで「ミュージック」を選んだときと同じく、広げずにそのまま切り替える
        Button { showAppPage?(.music) } label: {
            VStack(alignment: .leading, spacing: 2) {
                    Spacer(minLength: 0)
                    // 新しい Apple Music のロゴ（りんごと「music」。`AppleMusicWordmark`）を真ん中に大きく
                    AppleMusicWordmark(size: 30)
                        .foregroundStyle(.white)
                        .accessibilityHidden(true)
                        .frame(maxWidth: .infinity)
                    Spacer(minLength: 6)
                    Text(recentArtists.isEmpty ? "おすすめ・検索" : "最近聴いた")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    if !recentArtists.isEmpty {
                        Text(recentArtistsText)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(3)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background { AppleMusicCardBackground() }
            .cardShape(Self.corner)
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityLabel("Apple Music")
        .accessibilityHint("Apple Musicのページへ")
    }

    /// 最近聴いたアーティスト（新しい順。同じアーティストは1回。4人まで）
    private var recentArtists: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for play in plays where !play.artist.isEmpty && seen.insert(play.artist).inserted {
            result.append(play.artist)
            if result.count == 4 { break }
        }
        return result
    }

    /// 「A、B、C、およびその他」（ミュージックアプリのカードと同じ書き方）
    private var recentArtistsText: String {
        let names = recentArtists
        let more = Set(plays.prefix(200).map(\.artist)).count > names.count
        return names.joined(separator: "、") + (more ? "、およびその他" : "")
    }

    /// いちばん聴いたアーティストの写真を Apple Music のカタログから読む（そのアーティストの曲から、曲のアーティストをたどる）
    /// 見つからなかった・読めなかったときはジャケットにする（覚えるのは写真の有無が分かったときだけ）
    private func loadTopArtist(_ top: (name: String, count: Int, trackID: String?, artworkURL: URL?)?) async {
        guard let top else { return }
        if let known = Self.artistPhotos[top.name] { topArtistPhoto = (top.name, known); return }
        guard let trackID = top.trackID, MusicLinks.isCatalogID(trackID) else { topArtistPhoto = (top.name, nil); return }
        let artists = await AppleMusicCatalog.shared.artists(ofTrack: trackID)
        guard let artist = artists.first(where: { MusicTextMatching.matches($0.name, top.name) }) ?? artists.first,
              let page = try? await AppleMusicCatalog.shared.artistPage(id: artist.id) else {
            if !Task.isCancelled { topArtistPhoto = (top.name, nil) }
            return
        }
        guard !Task.isCancelled else { return }
        Self.artistPhotos[top.name] = page.imageURL
        topArtistPhoto = (top.name, page.imageURL)
    }

    /// カードに敷く画像。写真を探している間は nil（色の面だけ）
    private func topArtistBackground(_ top: (name: String, count: Int, trackID: String?, artworkURL: URL?)?) -> URL? {
        guard let top else { return nil }
        let photo: URL?? = topArtistPhoto?.name == top.name ? .some(topArtistPhoto?.url) : Self.artistPhotos[top.name]
        guard let photo else { return nil }
        return photo ?? top.artworkURL
    }

    // MARK: - 移る

    /// タイルから広げてページを移る（枠が分からなければ、横に送って移る）
    private func open(_ page: AppPage, from tile: String) {
        if let frame = tileFrames.frames[tile], let zoomToAppPage {
            zoomToAppPage(page, frame)
        } else {
            showAppPage?(page)
        }
    }

    // MARK: - 集計

    private var distanceText: (value: String, unit: String) {
        let meters = today.compactMap(\.distanceMeters).reduce(0, +)
        if meters >= 1000 { return (String(format: "%.1f", meters / 1000), "km") }
        return ("\(Int(meters.rounded()))", "m")
    }

    /// 今週いちばん聴いたアーティスト（名前・曲数と、写真を探すための最近の曲・そのジャケット）
    private var topArtist: (name: String, count: Int, trackID: String?, artworkURL: URL?)? {
        let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
        let groups = Dictionary(grouping: plays.prefix { $0.observedAt >= weekAgo }, by: \.artist)
        guard let top = groups.max(by: { $0.value.count < $1.value.count }) else { return nil }
        // plays は新しい順。カタログの曲を優先する
        let sample = top.value.first { MusicLinks.isCatalogID($0.trackID) } ?? top.value.first
        return (top.key, top.value.count, sample?.trackID, top.value.lazy.compactMap(\.artworkURL).first)
    }
}

/// 吹き出し（左の真ん中に、話し手を指す小さな角）
private struct SpeechBubble: Shape {
    /// 角の長さ（中身は、この分だけ右から始める）
    static let tail: CGFloat = 9

    func path(in rect: CGRect) -> Path {
        let body = CGRect(x: rect.minX + Self.tail, y: rect.minY, width: rect.width - Self.tail, height: rect.height)
        let bubble = Path(roundedRect: body, cornerRadius: 20, style: .continuous)
        let y = rect.midY
        var tail = Path()
        tail.move(to: CGPoint(x: body.minX + 1, y: y - 8))
        tail.addQuadCurve(to: CGPoint(x: rect.minX, y: y + 1), control: CGPoint(x: body.minX - 2, y: y - 1))
        tail.addQuadCurve(to: CGPoint(x: body.minX + 1, y: y + 8), control: CGPoint(x: body.minX - 1, y: y + 6))
        tail.closeSubpath()
        return bubble.union(tail)
    }
}

/// タイルの枠を覚えておく入れ物（観測されないので、書き換えても画面は描き直さない）
private final class TileFrames {
    var frames: [String: CGRect] = [:]
}

private extension View {
    /// 吹き出しの下地（タイルと同じ Liquid Glass。iOS 26 より前は、グループの背景の上に浮かぶ面）
    @ViewBuilder
    func speechBubble() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: SpeechBubble())
                .contentShape(SpeechBubble())
        } else {
            background(Color(uiColor: .secondarySystemGroupedBackground), in: SpeechBubble())
                .contentShape(SpeechBubble())
        }
    }

    /// タイルの下地。Liquid Glass の角の丸い面（iOS 26 より前は、グループの背景の上に浮かぶ面）
    @ViewBuilder
    func tile() -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: shape)
                .contentShape(shape)
        } else {
            background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
                .contentShape(shape)
        }
    }
}

/// 写真のカードの背景（ミュージックアプリの「あなたへのピックアップ」のアルバムのカード）。写真をカードいっぱいに敷き、
/// 下の方は写真をだんだん強くぼかしながら、写真の色（暗くしたもの）へ溶かす（文字が読めるように）。
/// 写真がなければ fallback の色のグラデーション
private struct PhotoCardBackground: View {
    let url: URL?
    let fallback: [Color]
    @State private var tint: Color?

    var body: some View {
        ZStack {
            LinearGradient(colors: fallback, startPoint: .topLeading, endPoint: .bottomTrailing)
            if let url {
                // 写真の大きさでカードが広がらないよう、カードの大きさの面に重ねて切り抜く
                GeometryReader { proxy in
                    // アーティストの写真はほぼ正方形。縦長のカードに敷きつめると左右が切れて人が見切れるので、
                    // 縦長のときは写真を幅いっぱい・上寄せで全部見せ、その下はぼかした写真でつなぐ（ミュージックアプリのカードと同じ）
                    let tall = proxy.size.height > proxy.size.width * 1.05
                    SizedArtworkImage(url: url) { phase in
                        if let image = phase.image {
                            ZStack(alignment: .top) {
                                image.resizable().scaledToFill()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                                    .blur(radius: tall ? 24 : 0, opaque: true)
                                    .clipped()
                                if tall {
                                    image.resizable().scaledToFit()
                                        .frame(width: proxy.size.width)
                                        // 写真の下の端は、ぼかした写真へ溶かす
                                        .mask(LinearGradient(stops: [.init(color: .black, location: 0.75),
                                                                     .init(color: .clear, location: 1)],
                                                             startPoint: .top, endPoint: .bottom))
                                }
                            }
                            // 下の方だけ、ぼかした写真を重ねる（だんだん強くぼける）
                            .overlay {
                                if !tall {
                                    image.resizable().scaledToFill()
                                        .frame(width: proxy.size.width, height: proxy.size.height)
                                        .blur(radius: 16, opaque: true)
                                        .clipped()
                                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0.45),
                                                                     .init(color: .black, location: 0.8)],
                                                             startPoint: .top, endPoint: .bottom))
                                }
                            }
                            .transition(.opacity)
                        } else { Color.clear }
                    }
                }
                .clipped()
            }
            LinearGradient(stops: [.init(color: .clear, location: 0.4),
                                   .init(color: (tint ?? .black).opacity(0.85), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(.easeOut(duration: 0.3), value: url)
        .task(id: url) { tint = if let url { await AlbumTint.color(for: url) } else { nil } }
    }
}

/// 続けて聴いた、同じアルバムの曲のまとまり（新しい順）。`first` はいちばん新しい曲
private struct AlbumRun: Identifiable {
    let first: TrackPlayRecord
    var count: Int
    var id: UUID { first.playID }

    /// 記録を、同じアルバムが続いた所ごとにまとめる（limit 個まで）
    static func runs(of plays: [TrackPlayRecord], limit: Int) -> [AlbumRun] {
        var runs: [AlbumRun] = []
        for play in plays {
            if let last = runs.last, sameAlbum(last.first, play) {
                runs[runs.count - 1].count += 1
            } else {
                if runs.count == limit { break }
                runs.append(AlbumRun(first: play, count: 1))
            }
        }
        return runs
    }

    /// 同じアルバムか（アルバム名とアーティスト名。アルバム名がない記録は、ジャケットが同じなら同じとみなす）
    private static func sameAlbum(_ a: TrackPlayRecord, _ b: TrackPlayRecord) -> Bool {
        if let albumA = a.album, let albumB = b.album, !albumA.isEmpty, !albumB.isEmpty {
            return albumA == albumB && a.artist == b.artist
        }
        guard let urlA = a.artworkURL, let urlB = b.artworkURL else { return false }
        return urlA == urlB
    }
}

/// Apple Music のカードの背景（ミュージックアプリの「New Music」のカードのような、ぼけた赤とピンクの面）
private struct AppleMusicCardBackground: View {
    private static let red = Color(red: 0.93, green: 0.2, blue: 0.24)
    private static let pink = Color(red: 0.96, green: 0.55, blue: 0.62)
    private static let light = Color(red: 0.99, green: 0.78, blue: 0.8)

    var body: some View {
        if #available(iOS 18.0, *) {
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.62, 0.42], [1, 0.5],
                [0, 1], [0.45, 1], [1, 1]
            ], colors: [
                Self.pink, Self.red, Self.light,
                Self.red, Self.light, Self.red,
                Self.pink, Self.red, Self.pink
            ])
        } else {
            LinearGradient(colors: [Self.red, Self.pink, Self.red], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

private extension View {
    /// 写真・地図のカードの形。中身を少し内側で角丸に切り抜き、その周りを Liquid Glass の縁で包む
    /// （中身がカードいっぱいだとガラスが隠れるので、縁の分だけ内側に入れる）。
    /// iOS 26 より前は、角を丸めて細い縁を付けるだけ
    @ViewBuilder
    func cardShape(_ corner: CGFloat) -> some View {
        let outer = RoundedRectangle(cornerRadius: corner, style: .continuous)
        if #available(iOS 26.0, *) {
            let inset: CGFloat = 5
            clipShape(RoundedRectangle(cornerRadius: corner - inset, style: .continuous))
                .padding(inset)
                .glassEffect(.regular.interactive(), in: outer)
                .contentShape(outer)
        } else {
            clipShape(outer)
                .overlay { outer.strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
                .contentShape(outer)
        }
    }
}

/// 押している間だけ少し縮める。iOS 26 以降はタイルの Liquid Glass（interactive）が押した動きを出すので、
/// こちらでは縮めない（同じ面に2つの変形のアニメーションが重なると、ガラスの光り方が崩れる）
private struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26.0, *) {
            configuration.label
                .foregroundStyle(.primary)
        } else {
            configuration.label
                .foregroundStyle(.primary)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.snappy(duration: 0.2), value: configuration.isPressed)
        }
    }
}
