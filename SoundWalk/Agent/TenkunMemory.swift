import Foundation
import SoundWalkCore

/// 点くんと話した内容と、点くんが覚えたユーザーのこと（好み・習慣など）。
/// この iPhone の中（Application Support の Tenkun.json）に保存する。
/// 次に話すときは、覚えたことと最近の会話を点くんに渡して、続きから話せるようにする
@MainActor @Observable
final class TenkunMemory {
    static let shared = TenkunMemory()

    struct Message: Identifiable, Codable, Equatable {
        var id = UUID()
        var isUser: Bool
        var text: String
        var date = Date()
        /// 点くんが出したプレイリストの案
        var playlist: PlaylistProposal?
        var track: TrackInfo?
        var listeningArtists: [String]?
        var playbackTracks: [TrackInfo]?
        /// 発売年だけを言い直したときに引き継ぐ、年を除いた選曲の条件。
        var selectionText: String?

        var playbackTarget: [TrackInfo] {
            playbackTracks ?? playlist?.tracks ?? track.map { [$0] } ?? []
        }
        /// 答える前に調べたこと（記録・Apple Music など）。答えの上に「調べたこと」として出す
        var steps: [Step]?
        /// 点くんが読み取った、ユーザーのしてほしいこと（「アーティスト本人の曲を集める（LOLUET）」など）
        var intent: String?
        /// 返事を書き始めるまでに考えた時間（秒）
        var thinkingSeconds: Double?
        /// アーティストのことを聞かれたときに出す、アーティストのカード
        var artist: ArtistProfile?
    }

    /// 以前の集計も、保存された質問の種類と名前の一覧から表示できる。
    static func listeningArtists(in message: Message) -> [String]? {
        if let names = message.listeningArtists { return names }
        guard let intent = message.intent, intent.hasSuffix("聴いたアーティスト"),
              TenkunRecords.question(for: intent)?.kind == .topArtists else { return nil }
        let lines = message.text.split(whereSeparator: \.isNewline)
        guard !lines.isEmpty, lines.allSatisfy({ $0.hasPrefix("- ") && $0.count > 2 }) else { return nil }
        return lines.map { String($0.dropFirst(2)) }
    }

    /// Apple Music で見つけたアーティストのカード。以前の基本情報やメンバーも引き続き読める。
    struct ArtistProfile: Codable, Equatable {
        struct Fact: Codable, Equatable, Identifiable {
            var label: String
            var value: String
            var id: String { label + value }
        }
        var name: String
        var genres: [String] = []
        var artworkURL: URL?
        /// Apple Music のアーティストのページ
        var url: URL?
        /// 基本情報（結成・デビュー・出身・所属など）
        var facts: [Fact] = []
        /// メンバー（グループのとき。「KARINA」「2000年4月11日生まれ・韓国」など）
        var members: [Fact] = []
        var topSongs: [String] = []
        var latest: String?
    }

    /// 点くんが答える前に調べたことの1つ
    struct Step: Identifiable, Codable, Equatable {
        enum Kind: String, Codable {
            case records, catalog, playlist, memory, web

            var symbol: String {
                switch self {
                case .records: "figure.walk"
                case .catalog: "music.note"
                case .playlist: "music.note.list"
                case .memory: "brain"
                case .web: "globe"
                }
            }
        }

        var id = UUID()
        var kind: Kind
        /// 調べている間・調べ終えたあとの文（「今週の記録を調べています」→「今週の記録を見たよ」）
        var title: String
        var isDone = false
        /// 調べた先（アーティスト・曲など。画像があれば一緒に出す）
        var sources: [Source] = []
    }

    struct Source: Identifiable, Codable, Equatable {
        var id = UUID()
        var name: String
        var artworkURL: URL?
        /// 開ける先（Apple Music のページなど）
        var url: URL?
    }

    /// 点くんが提案したプレイリスト（カタログで見つかった曲だけ）
    struct PlaylistProposal: Codable, Equatable {
        var title: String
        var reason: String
        var tracks: [TrackInfo]
        /// Apple Music に保存したプレイリストを開くリンク（保存していなければ nil）
        var savedURL: URL?
        var isSaved = false
    }

    struct Note: Identifiable, Codable, Equatable {
        var id = UUID()
        var text: String
        var date = Date()
    }

    private(set) var messages: [Message] = []
    private(set) var notes: [Note] = []
    /// まだ見ていない、点くんからの提案（季節のプレイリストなど）。ホームの点くんのタイルで知らせる
    private(set) var unseenProposalID: UUID?
    /// 今、点くんが答えている文（道具で作ったプレイリストの案をここに付ける。残さない）
    @ObservationIgnored var respondingID: UUID?

    /// 残しておく数（古いものから消す）
    private static let messageLimit = 400
    private static let noteLimit = 40

    private struct Stored: Codable {
        var messages: [Message]
        var notes: [Note]
        var unseen: UUID?
    }

    private static let fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("Tenkun.json")

    private init() {
        guard let url = Self.fileURL, let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        messages = stored.messages
        notes = stored.notes
        unseenProposalID = stored.unseen
    }

    // MARK: - 話した内容

    func append(_ message: Message) {
        messages.append(message)
        if messages.count > Self.messageLimit { messages.removeFirst(messages.count - Self.messageLimit) }
    }

    /// 話している途中の文を書き換える（保存は話し終えたときにまとめて）
    func update(_ id: UUID, text: String? = nil, playlist: PlaylistProposal? = nil, track: TrackInfo? = nil, playbackTracks: [TrackInfo]? = nil, listeningArtists: [String]? = nil) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        if let text { messages[index].text = text }
        if let playlist { messages[index].playlist = playlist }
        if let track { messages[index].track = track }
        if let playbackTracks { messages[index].playbackTracks = playbackTracks }
        if let listeningArtists { messages[index].listeningArtists = listeningArtists }
    }

    /// 読み取ったこと・考えた時間を残す
    func updateThinking(_ id: UUID, intent: String? = nil, seconds: Double? = nil, artist: ArtistProfile? = nil,
                        selectionText: String? = nil) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        if let artist { messages[index].artist = artist }
        if let intent { messages[index].intent = intent }
        if let seconds { messages[index].thinkingSeconds = seconds }
        if let selectionText { messages[index].selectionText = selectionText }
    }

    /// 今答えている文に、調べ始めたことを足す（返した id で、調べ終えたら `finishStep` を呼ぶ）
    func startStep(_ kind: Step.Kind, _ title: String) -> UUID? {
        guard let id = respondingID, let index = messages.firstIndex(where: { $0.id == id }) else { return nil }
        let step = Step(kind: kind, title: title)
        messages[index].steps = (messages[index].steps ?? []) + [step]
        return step.id
    }

    func finishStep(_ stepID: UUID?, title: String? = nil, sources: [Source] = []) {
        guard let stepID, let index = messages.firstIndex(where: { $0.steps?.contains { $0.id == stepID } == true }),
              let s = messages[index].steps?.firstIndex(where: { $0.id == stepID }) else { return }
        if let title { messages[index].steps?[s].title = title }
        messages[index].steps?[s].sources = sources
        messages[index].steps?[s].isDone = true
    }

    /// 答え終えたとき、調べ終えていないことを終えた印にする（途中で止まったときなど）
    func finishAllSteps(_ id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }), let steps = messages[index].steps else { return }
        messages[index].steps = steps.map { var step = $0; step.isDone = true; return step }
    }

    func clearMessages() {
        messages = []
        unseenProposalID = nil
        save()
    }

    // MARK: - 点くんからの提案

    /// 点くんから話しかけて、プレイリストを提案する（まだ見ていない印を付ける）
    func addProposal(text: String, proposal: PlaylistProposal) {
        let message = Message(isUser: false, text: text, playlist: proposal)
        append(message)
        unseenProposalID = message.id
        save()
    }

    /// まだ見ていない提案
    var unseenProposal: Message? {
        unseenProposalID.flatMap { id in messages.first { $0.id == id } }
    }

    func markProposalSeen() {
        guard unseenProposalID != nil else { return }
        unseenProposalID = nil
        save()
    }

    // MARK: - 覚えたこと

    /// 覚える（同じ・よく似たことはもう覚えていれば足さない）。足したら true
    @discardableResult
    func remember(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !notes.contains(where: { MusicTextMatching.matches($0.text, text) }) else { return false }
        notes.append(Note(text: String(text.prefix(120))))
        if notes.count > Self.noteLimit { notes.removeFirst(notes.count - Self.noteLimit) }
        save()
        return true
    }

    func forget(_ id: UUID) {
        notes.removeAll { $0.id == id }
        save()
    }

    func forgetAll() {
        notes = []
        save()
    }

    // MARK: - 保存

    func save() {
        guard let url = Self.fileURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Stored(messages: messages, notes: notes, unseen: unseenProposalID)).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
