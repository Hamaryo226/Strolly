import SoundWalkCore
import SwiftUI

/// 点くんと話すページ。端末の中の Apple Intelligence（Foundation Models）で、記録や音楽のことに答え、プレイリストを提案する。
/// 話した内容と覚えたことはこの iPhone の中に残し（`TenkunMemory`）、次に開いたときも続きから話せる
@available(iOS 26.0, *)
struct TenkunChatView: View {
    var onOpenPlayer: () -> Void = {}
    var onComposerVisibilityChange: (Bool) -> Void = { _ in }
    private let chat = TenkunChat.shared
    @Environment(AppModel.self) private var model
    @State private var artistRoute: MusicRoute?
    @State private var draft = ""
    @State private var showsNotes = false
    @State private var confirmsClear = false
    @FocusState private var focused: Bool

    private var memory: TenkunMemory { .shared }

    private static let suggestions = ["シティポップとAORの違いは？", "この曲の作詞・作曲は誰？",
                                      "今週よく聴いた曲は？", "散歩に合うプレイリストを作って"]

    var body: some View {
        // 話せない端末でも、点くんからの提案（季節のプレイリストなど）や前の話は見られるようにする
        conversation
        .background(Color(uiColor: .systemBackground))
        // 点くんを上の真ん中に浮かべる（上のバーの高さに重ね、話す中身はその下を流れる）
        .overlay(alignment: .top) {
            TenkunAvatar(mood: avatarMood)
                .offset(y: -38)
        }
        .navigationTitle("点くん")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            // 名前は点くんの下に出すので、バーの真ん中は空ける
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("覚えていること", systemImage: "brain") { showsNotes = true }
                    Button("話した内容を消す", systemImage: "trash", role: .destructive) { confirmsClear = true }
                        .disabled(memory.messages.isEmpty || chat.isResponding)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("その他")
            }
        }
        .confirmationDialog("話した内容を消しますか？", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("話した内容を消す", role: .destructive) { chat.clearConversation() }
        } message: {
            Text("覚えていることは残ります。覚えていることは「覚えていること」から消せます。")
        }
        .musicDestination($artistRoute, onOpenPlayer: onOpenPlayer)
        .onChange(of: artistRoute) { _, route in onComposerVisibilityChange(route == nil) }
        .sheet(isPresented: $showsNotes) { TenkunNotesView() }
        .task {
            chat.prepare()
            TenkunMemory.shared.markProposalSeen()
        }
    }

    /// 上の点くんの表情（考え中・話している・話せない・ふだん）
    private var avatarMood: TenkunFace.Mood {
        if chat.unavailableReason != nil { return .sleepy }
        guard chat.isResponding else { return .smile }
        return memory.messages.last?.text.isEmpty == false ? .talking : .thinking
    }

    // MARK: - 話す

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    greeting
                    ForEach(memory.messages) { message in
                        row(message).id(message.id)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 16)
                .padding(.top, 96)
                .padding(.bottom, 12)
            }
            .defaultScrollAnchor(.bottom)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            // 開いたとき、いちばん新しい話（提案のカードのボタンまで）が入力欄に隠れないよう、最後まで送る
            .task {
                try? await Task.sleep(for: .milliseconds(150))
                proxy.scrollTo("end", anchor: .bottom)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: memory.messages.last?.text) {
                proxy.scrollTo("end", anchor: .bottom)
            }
            .onChange(of: memory.messages.last?.steps) {
                withAnimation(.snappy) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: memory.messages.last?.playlist) {
                withAnimation(.snappy) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: memory.messages.last?.track) {
                proxy.scrollTo("end", anchor: .bottom)
            }
            .onChange(of: memory.messages.count) {
                withAnimation(.snappy) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            TenkunComposer(draft: $draft, focus: $focused, unavailableReason: chat.unavailableReason,
                           isResponding: chat.isResponding, onSend: { send(draft) }, onOpenPlayer: onOpenPlayer)
        }
    }

    /// 最初のあいさつと、聞けることの例
    private var greeting: some View {
        VStack(spacing: 12) {
            Text("記録のことも音楽のことも、気軽に話しかけてね")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("会話と記録はこのiPhoneに保存するよ。ウェブで調べるときは、音楽の検索キーワードを検索サービスに送るよ。")
                .multilineTextAlignment(.center)
                .font(.caption)
                .foregroundStyle(.secondary)
            if memory.messages.isEmpty && chat.unavailableReason == nil {
                VStack(spacing: 8) {
                    ForEach(Self.suggestions, id: \.self) { text in
                        Button(text) { send(text) }
                            .font(.subheadline)
                            .glassButton()
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    /// 話の1つ。ユーザーの言葉は右に寄せた薄い吹き出し、点くんの返事は吹き出しなしで画面の幅いっぱいに書く
    @ViewBuilder
    private func row(_ message: TenkunMemory.Message) -> some View {
        if message.isUser {
            HStack {
                Spacer(minLength: 56)
                Text(message.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 20))
                    .textSelection(.enabled)
            }
            .padding(.top, 8)
        } else {
            let isCurrent = chat.isResponding && message.id == memory.messages.last?.id
            VStack(alignment: .leading, spacing: 10) {
                // 考え中・調べていること（答え始めたら「考えた時間」の1行にし、押すと思考内容を開く）
                if isCurrent || message.thinkingSeconds != nil || !(message.steps ?? []).isEmpty {
                    TenkunActivityView(message: message, isActive: isCurrent)
                }
                if let names = TenkunMemory.listeningArtists(in: message) {
                    TenkunListeningArtists(names: names) { artist in
                        focused = false
                        artistRoute = .artist(artist)
                    }
                } else if let profile = message.artist {
                    // アーティストのこと: はじめの紹介 → カード（基本情報・メンバー・代表曲）→ 最近の活動
                    let parts = Self.split(message.text)
                    if !parts.intro.isEmpty { TenkunRichText(text: parts.intro) }
                    TenkunArtistCard(profile: profile)
                    if !parts.rest.isEmpty { TenkunRichText(text: parts.rest) }
                } else if !message.text.isEmpty {
                    TenkunRichText(text: message.text)
                }
                let webSources = (message.steps ?? []).filter { $0.kind == .web }.flatMap(\.sources)
                if !webSources.isEmpty {
                    Text("ウェブの出典").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(webSources) { SourceChip(source: $0, kind: .web) }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                if let playlist = message.playlist {
                    TenkunPlaylistCard(messageID: message.id, proposal: playlist)
                } else if let track = message.track {
                    TenkunTrackButton(track: track, standalone: true) {
                        Task {
                            do {
                                try await model.play(tracks: [track], from: 0)
                            } catch {
                                TopBanner.shared.report(error)
                            }
                        }
                    }
                    .accessibilityIdentifier("tenkun.track.play")
                }
            }
        }
    }

    /// 最初の見出しの前（紹介）と、見出しから後に分ける
    private static func split(_ text: String) -> (intro: String, rest: String) {
        guard let range = text.range(of: "\n#") ?? (text.hasPrefix("#") ? text.startIndex..<text.index(after: text.startIndex) : nil) else {
            return (text, "")
        }
        return (String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines),
                String(text[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !chat.isResponding else { return }
        draft = ""
        chat.send(text, nowPlaying: model.coordinator.nowPlaying?.track) { mode, tracks in
            switch mode {
            case .now: try await model.play(tracks: tracks, from: 0)
            case .next, .later: try await AppleMusicCatalog.shared.enqueueSongs(ids: tracks.map(\.id), next: mode == .next)
            case .skipNext: try await model.playQueueItem(at: 0)
            }
        }
    }
}

/// 点くんが覚えていること（見る・消す）
@available(iOS 26.0, *)
private struct TenkunNotesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsForgetAll = false
    private var memory: TenkunMemory { .shared }

    var body: some View {
        NavigationStack {
            List {
                if memory.notes.isEmpty {
                    Text("まだ何も覚えていないよ。好きな音楽や、よく歩く時間を話してくれたら覚えておくね。")
                        .foregroundStyle(.secondary)
                } else {
                    Section {
                        ForEach(memory.notes.reversed()) { note in
                            Text(note.text)
                        }
                        .onDelete { offsets in
                            let reversed = Array(memory.notes.reversed())
                            for index in offsets { memory.forget(reversed[index].id) }
                        }
                    } footer: {
                        Text("話した内容から点くんが覚えたことです。左にスワイプすると忘れさせられます。このiPhoneの中にだけ残ります。")
                    }
                    Section {
                        Button("すべて忘れる", role: .destructive) { confirmsForgetAll = true }
                    }
                }
            }
            .navigationTitle("覚えていること")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") { dismiss() }
                }
            }
            .confirmationDialog("覚えていることをすべて忘れますか？", isPresented: $confirmsForgetAll, titleVisibility: .visible) {
                Button("すべて忘れる", role: .destructive) { memory.forgetAll() }
            }
        }
    }
}
