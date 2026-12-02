import SwiftUI

private struct LyricTickRequest: Equatable {
    let timeline: LyricPlaybackTimeline
    /// 停止中は観測した位置が変わったときだけ、表示を更新する。
    let pausedPosition: Int?
    let outputRevision: UInt64
    let playheadRevision: UInt64
}

/// 今歌っている1行だけを出す（ジャケットが背景に溶けていく所に重ねる）。曲名と見間違えないよう、見た目を変えている:
/// - 中央揃え。入りきらなければ折り返す
/// - 単語・音節の実際の時刻がある行だけ、歌に合わせて薄い文字を白く塗り進める。
///   行ごとの時刻しかない歌詞は、今の行全体を一度に白くする。
///   塗りの先端は、文字の途中まで柔らかい境目で塗る（`LyricSweepText`）
/// - 入りきらなければ折り返す（lineLimit が nil なら行の数を限らない）
/// - 少し小さく、丸みのある書体
/// - 前奏・間奏の間は「…」の3つの点を出し、次の歌い出しまでの時間に合わせて1つずつ明るくする（点の並びはゆっくり呼吸する）
/// 行が変わると、ミュージックアプリと同じく、その場でぼかしながら少し縮んで消え、次の行がぼけた所から浮かび上がる
/// - ガラスに載せるとき（`chrome`）は、後ろで重ねて歌う声を、本文とは別の小さなガラスに分けて本文の下に出す
struct LyricsLine: View {
    let timeline: LyricPlaybackTimeline
    let isPlaying: Bool
    /// 今の曲内位置（ミリ秒）
    let positionMs: () -> Int
    var font: Font = .system(.headline, design: .default).weight(.bold)
    /// 後ろで重ねて歌う声の書体（本文より小さく）
    var backgroundFont: Font = .system(.subheadline, design: .default).weight(.bold)
    var lineLimit: Int? = 3
    /// 暗いガラスに載せるときの形。渡すと、後ろで重ねて歌う声は本文のガラスの下に、別の小さなガラスで出す。
    /// nil なら、ガラスは使う側で敷き、後ろの声は本文の下に小さく添える
    var chrome: LyricChrome? = nil
    var playheadRevision: () -> UInt64 = { 0 }

    @State private var current: LyricLine?
    @Environment(\.reducesMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(LyricsSettings.sweepKey) private var swept = true

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .lyricSwap
    }

    private var heardMs: Int { positionMs() - LyricsOutputTiming.shared.milliseconds }

    var body: some View {
        let tick = scenePhase == .active
            ? LyricTickRequest(timeline: timeline, pausedPosition: isPlaying ? nil : heardMs,
                               outputRevision: LyricsOutputTiming.shared.routeRevision,
                               playheadRevision: playheadRevision()) : nil
        Group {
            if let chrome {
                // 後ろで重ねて歌う声は、本文のガラスの下に、別の小さなガラスで出す
                VStack(spacing: 6) {
                    mainLine(showsBackground: false)
                        .lyricChrome(chrome)
                    if let line = shownLine, !line.isInterlude, !line.background.isEmpty {
                        backgroundLine(line)
                            .lyricChrome(chrome.small)
                            .transition(transition)
                    }
                }
                .animation(.spring(duration: 0.45, bounce: 0), value: shownLine?.background)
            } else {
                mainLine(showsBackground: true)
            }
        }
        // 横幅は文字に合わせる（後ろに敷くガラスが、文字に沿うように）
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("歌詞")
        .accessibilityValue({
            guard let line = shownLine, !line.text.isEmpty else { return "間奏" }
            return line.background.isEmpty ? line.text : "\(line.text)（\(line.background)）"
        }())
        .onChange(of: LyricsOutputTiming.shared.milliseconds) {
            // イヤホン接続で補正が増えたときは、再生位置の揺れを抑える「前の行を保つ」判定を持ち越さない。
            current = timeline.currentLine(heardMs: heardMs, previous: nil)
        }
        .task(id: tick) {
            guard let tick else { return }
            var firstUpdate = true
            while !Task.isCancelled {
                LyricsOutputTiming.shared.refreshIfNeeded()
                let position = tick.pausedPosition ?? heardMs
                let now = tick.timeline.currentLine(heardMs: position, previous: firstUpdate ? nil : current)
                firstUpdate = false
                if now != current {
                    withAnimation(.spring(duration: 0.45, bounce: 0)) { current = now }
                }
                guard tick.pausedPosition == nil else { return }
                try? await Task.sleep(for: tick.timeline.updateDelay(after: position))
            }
        }
    }

    private var shownLine: LyricLine? { current ?? timeline.lines.first }

    /// 今の行（行ごとに作り直し、ZStack の中で重ねて出入りさせる）。
    /// showsBackground が true なら、後ろで重ねて歌う声を本文の下に小さく添える（ミュージックアプリと同じ）
    private func mainLine(showsBackground: Bool) -> some View {
        ZStack {
            if let line = shownLine {
                let timing = line.isInterlude ? nil : timeline.glyphTiming(for: line)
                let animates = line.isInterlude || (swept && (timing?.hasWordTiming == true || (showsBackground && timing?.hasBackgroundWordTiming == true)))
                TimelineView(.animation(minimumInterval: 1 / 30, paused: scenePhase != .active || !isPlaying || current == nil || !animates)) { context in
                    let active = current?.id == line.id
                    if line.isInterlude {
                        let progress = active || current == nil ? timeline.progress(line, heardMs: heardMs) : 0
                        InterludeDots(progress: progress, date: context.date, isPlaying: isPlaying && !reduceMotion)
                    } else if let timing {
                        let heard = active && animates ? heardMs : 0
                        VStack(spacing: 2) {
                            LyricSweepText(line: line, styles: timing.glyphs(heardMs: heard, active: active, swept: swept))
                                .font(font)
                                .lineLimit(lineLimit)
                            if showsBackground, !line.background.isEmpty {
                                backgroundText(line, timing: timing, heardMs: heard, active: active)
                            }
                        }
                        .lyricTextStyle()
                    }
                }
                .id(line.id)
                .transition(transition)
            }
        }
    }

    /// 後ろで重ねて歌う声だけ（別のガラスに載せるとき）。行が変わると、本文と同じようにその場で入れ替える
    private func backgroundLine(_ line: LyricLine) -> some View {
        ZStack {
            let timing = timeline.glyphTiming(for: line)
            let animates = swept && timing.hasBackgroundWordTiming
            TimelineView(.animation(minimumInterval: 1 / 30, paused: scenePhase != .active || !isPlaying || current == nil || !animates)) { _ in
                backgroundText(line, timing: timing, heardMs: heardMs, active: current?.id == line.id)
                    .lyricTextStyle()
            }
            .id(line.id)
            .transition(transition)
        }
    }

    private func backgroundText(_ line: LyricLine, timing: LyricGlyphTiming, heardMs: @autoclosure () -> Int, active: Bool) -> some View {
        LyricSweepText(text: line.background,
                       styles: timing.backgroundGlyphs(heardMs: heardMs(), active: active, swept: swept))
            .font(backgroundFont)
            .lineLimit(2)
    }
}

/// 1行の歌詞を載せる、暗いガラス（余白と角の丸み）
struct LyricChrome: Equatable {
    var horizontal: CGFloat
    var vertical: CGFloat
    var cornerRadius: CGFloat

    /// 後ろで重ねて歌う声を載せる、一回り小さなガラス
    var small: LyricChrome {
        LyricChrome(horizontal: horizontal * 0.8, vertical: vertical * 0.7, cornerRadius: cornerRadius * 0.8)
    }
}

extension View {
    /// 歌詞を暗いガラスに載せる。文字はガラスの形の内側だけに描く
    /// （長い行から短い行へ変わる間、消えかけの長い行がガラスからはみ出さない）
    func lyricChrome(_ chrome: LyricChrome) -> some View {
        padding(.horizontal, chrome.horizontal)
            .padding(.vertical, chrome.vertical)
            .clipShape(RoundedRectangle(cornerRadius: chrome.cornerRadius, style: .continuous))
            .background { Color.clear.glassCard(cornerRadius: chrome.cornerRadius, tint: .black) }
    }

    /// 歌詞の文字の並べ方と、ジャケットの上に重ねても読めるように、文字の形に沿った柔らかい影
    fileprivate func lyricTextStyle() -> some View {
        multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .shadow(color: .black.opacity(0.55), radius: 8)
    }
}

/// 文字の描き方を持たせる印（描くときに読む）
private struct LyricGlyph: TextAttribute {
    var style: LyricGlyphStyle
}

/// 塗り進める歌詞の文字。iOS 18 からは文字の形の中で塗りの先端を描き、文字の途中まで柔らかい境目で塗る。
/// 塗られた文字は少し浮き、長く伸ばす単語は光って少し大きくなる（ミュージックアプリと同じ）。
/// iOS 17 では文字ごとに明るさを変える（先端の文字は途中の明るさ）
struct LyricSweepText: View {
    let text: String
    let styles: LyricGlyphStyles
    var dim: Double = 0.35
    /// 浮き・光の効き。今の行で1。行が終わるときに0にすると、ばねで元の高さへ下りる
    var activeness: Double = 1

    init(line: LyricLine, styles: LyricGlyphStyles, dim: Double = 0.35, activeness: Double = 1) {
        self.init(text: line.text, styles: styles, dim: dim, activeness: activeness)
    }

    init(text: String, styles: LyricGlyphStyles, dim: Double = 0.35, activeness: Double = 1) {
        self.text = text
        self.styles = styles
        self.dim = dim
        self.activeness = activeness
    }

    var body: some View {
        if #available(iOS 18.0, *) {
            segments
                .foregroundStyle(.white)
                .textRenderer(LyricSweepRenderer(dim: dim, activeness: activeness))
        } else {
            Text(attributedText)
        }
    }

    private var attributedText: AttributedString {
        switch styles {
        case .uniform(let style):
            var result = AttributedString(text)
            result.foregroundColor = Color.white.opacity(dim + (1 - dim) * style.fill)
            return result
        case let .timed(completed, changing, glyphs, remaining):
            var result = AttributedString()
            func append(_ text: String, style: LyricGlyphStyle) {
                guard !text.isEmpty else { return }
                var piece = AttributedString(text)
                piece.foregroundColor = Color.white.opacity(dim + (1 - dim) * style.fill)
                result.append(piece)
            }
            append(String(completed), style: .completed)
            for (character, style) in zip(changing, glyphs) { append(String(character), style: style) }
            append(String(remaining), style: .init())
            return result
        }
    }

    /// 描き方が同じ文字をまとめて、印を付けた文字のつながりにする（塗り終わり・未だの所は長くまとまる）
    private var segments: Text {
        switch styles {
        case .uniform(let style):
            return Text(verbatim: text).customAttribute(LyricGlyph(style: style.rounded))
        case let .timed(completed, changing, glyphs, remaining):
            return segments(completed: completed, changing: changing, glyphs: glyphs, remaining: remaining)
        }
    }

    private func segments(completed: Substring, changing: Substring, glyphs: [LyricGlyphStyle], remaining: Substring) -> Text {
        var result = Text(verbatim: "")
        var buffer = ""
        var current: LyricGlyphStyle?
        func flush() {
            guard !buffer.isEmpty, let style = current else { return }
            result = result + Text(verbatim: buffer).customAttribute(LyricGlyph(style: style))
            buffer = ""
        }
        func append(style: LyricGlyphStyle, contents: (inout String) -> Void) {
            // 動いている文字は1文字ずつ（それぞれの形の中で先端・浮き・光を描く）
            if style.isMoving || style != current { flush() }
            current = style
            contents(&buffer)
            if style.isMoving { flush() }
        }
        if !completed.isEmpty { append(style: .completed) { $0.append(contentsOf: completed) } }
        for (character, style) in zip(changing, glyphs) { append(style: style.rounded) { $0.append(character) } }
        if !remaining.isEmpty { append(style: .init()) { $0.append(contentsOf: remaining) } }
        flush()
        return result
    }
}

/// 歌詞の文字を描く。薄く描いた上に、塗った所まで白を重ねる（境目は柔らかく）。
/// 塗られた文字は少し上へ浮かせ、光る文字は大きくして白い光をにじませる
@available(iOS 18.0, *)
private struct LyricSweepRenderer: TextRenderer {
    let dim: Double
    var activeness: Double

    /// 浮く高さ（文字の高さに対する割合）・光るときに足す浮きと大きさ
    static let liftEm: CGFloat = 0.06
    static let glowLiftEm: CGFloat = 0.04
    static let glowScale: CGFloat = 0.1

    var animatableData: Double {
        get { activeness }
        set { activeness = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let effect = CGFloat(min(max(activeness, 0), 1))
        for line in layout {
            for run in line {
                let style = run[LyricGlyph.self]?.style ?? LyricGlyphStyle()
                if style.fill == 1, effect == 0 || (style.lift == 0 && style.glow == 0) {
                    context.draw(run)
                    continue
                }
                let rect = run.typographicBounds.rect
                var glyph = context
                let glow = style.glow * effect
                let rise = (style.lift * Self.liftEm + style.glow * Self.glowLiftEm) * rect.height * effect
                if rise != 0 { glyph.translateBy(x: 0, y: -rise) }
                if glow > 0.005 {
                    let scale = 1 + Self.glowScale * glow
                    glyph.translateBy(x: rect.midX, y: rect.midY)
                    glyph.scaleBy(x: scale, y: scale)
                    glyph.translateBy(x: -rect.midX, y: -rect.midY)
                    glyph.addFilter(.shadow(color: .white.opacity(0.75 * glow), radius: rect.height * 0.3 * glow))
                }
                drawFill(run, rect: rect, value: style.fill, in: glyph)
            }
        }
    }

    private func drawFill(_ run: Text.Layout.Run, rect: CGRect, value: CGFloat, in context: GraphicsContext) {
        if value >= 1 {
            context.draw(run)
            return
        }
        var faint = context
        faint.opacity = dim
        faint.draw(run)
        guard value > 0 else { return }
        // 境目のぼかしの幅。進み0で全部薄く、1で全部白になるよう、ぼかしの分だけ外から入れる
        let feather = min(rect.width * 0.45, 7)
        let leftToRight = run.layoutDirection == .leftToRight
        let travel = (rect.width + feather * 2) * value
        let edge = leftToRight ? rect.minX - feather + travel : rect.maxX + feather - travel
        var lit = context
        lit.clipToLayer { mask in
            let solid = Color.black, clear = Color.black.opacity(0)
            mask.fill(Path(rect.insetBy(dx: -2, dy: -rect.height)),
                      with: .linearGradient(Gradient(colors: [solid, clear]),
                                            startPoint: CGPoint(x: edge + (leftToRight ? -feather : feather), y: 0),
                                            endPoint: CGPoint(x: edge + (leftToRight ? feather : -feather), y: 0)))
        }
        lit.draw(run)
    }
}

/// 歌詞を画面いっぱいに出す（ミュージックアプリの歌詞の画面と同じ）。
/// - 全部の行を大きな文字で並べ、今の行を画面の上の方に保つ。今の行は塗り進め、ほかの行は薄く、離れるほど少しぼかす
/// - 明るくするのは、行の歌い始めから歌い終わりまで。デュエットで重ねて歌う行は一緒に明るくする
/// - 塗られた文字は少し浮き、長く伸ばす単語は光る。行が終わると、ばねで元の高さへ戻る
/// - 訳・読み（Apple Music の歌詞）は行の下に小さく出す（設定で切り替える）
/// - 行が変わると、ミュージックアプリと同じく行ごとに少しずつ遅れて上へ送る（今の行の上はすぐ、下の行ほど遅れて
///   波のように追いかける）。送り・薄さ・ぼかし・大きさは同じばねで動かす
/// - 前奏・間奏は、その間だけ「…」を出す
/// - 指で送れる（離すと勢いで少し進む。端では引っ張られる）。送っている間と、そのあと少しの間は自動で送らず、
///   ぼかしも外す。そのあと今の行へ戻る
/// - 行をタップすると、その行の歌い出しへ移る（指で送ったあとに離した指は、タップにしない）
///
/// ScrollView の scrollTo では行ごとに遅らせられず、横にも合わせようとして一瞬左へずれることがあったので、
/// 並べた行それぞれを、送る量だけ自分でずらす
struct LyricsFullView: View {
    let timeline: LyricPlaybackTimeline
    let isPlaying: Bool
    let positionMs: () -> Int
    var onSeek: (Int) -> Void = { _ in }
    var playheadRevision: () -> UInt64 = { 0 }

    /// 指で送ったあと、自動で送るのを再開するまでの時間（秒）
    static let manualScrollHold: TimeInterval = 3
    /// 指で送ったあと、行のタップを受けない時間（秒）
    static let tapAfterDragGuard: TimeInterval = 0.35
    /// 今の行を置く高さ（画面の高さに対する割合）
    static let anchor: CGFloat = 0.18
    /// 上の余白
    static let topInset: CGFloat = 40
    /// 下の行ほど遅らせる量（秒/行）と、その上限
    static let stagger: Double = 0.045
    static let maxStagger: Double = 0.4
    /// 行の送り（ミュージックアプリと同じく、跳ねずに滑らかに止まる）
    static let lineSpring = Animation.spring(response: 0.62, dampingFraction: 0.9)

    @State private var current: LyricLine?
    /// 今明るくしている行
    @State private var activeIDs: Set<Int> = []
    /// 送りの基準にしている行（指で送っている間は変えない）
    @State private var anchorID: Int?
    @State private var heights: [Int: CGFloat] = [:]
    @State private var stackHeight = Self.topInset
    @State private var viewHeight: CGFloat = 0
    @Namespace private var viewport
    @State private var manualScroll = LyricManualScroll()
    @State private var dragStart: CGFloat?
    @State private var resumeScrollAt: ContinuousClock.Instant?
    /// 行の高さを測り終え、開く動き（プレイヤーの歌詞タブへの切り替え）が終わるまでは動かさない。
    /// 開く途中で行が変わっても、切り替えの動きと行の動きが重ならないように
    @State private var ready = false
    @Environment(\.reducesMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(LyricsSettings.sweepKey) private var swept = true
    @AppStorage(LyricsSettings.translationKey) private var showsTranslation = true
    @AppStorage(LyricsSettings.transliterationKey) private var showsTransliteration = false

    private var lines: [LyricLine] { timeline.lines }
    private var heardMs: Int { positionMs() - LyricsOutputTiming.shared.milliseconds }

    private var isHolding: Bool { dragStart != nil || resumeScrollAt != nil }

    /// 行の上端（並べた中での位置）
    private func top(of index: Int) -> CGFloat {
        Self.topInset + lines.prefix(index).reduce(0) { $0 + (heights[$1.id] ?? 0) }
    }

    /// 自動で送る量（基準の行を、画面の上の方に置く）
    private func autoScroll(anchorIndex: Int) -> CGFloat {
        guard !lines.isEmpty else { return 0 }
        return top(of: anchorIndex) - viewHeight * Self.anchor
    }

    var body: some View {
        let anchorIndex = anchorID.flatMap(timeline.index(of:)) ?? 0
        let scroll = autoScroll(anchorIndex: anchorIndex)
        let tick = scenePhase == .active
            ? LyricTickRequest(timeline: timeline, pausedPosition: isPlaying ? nil : heardMs,
                               outputRevision: LyricsOutputTiming.shared.routeRevision,
                               playheadRevision: playheadRevision()) : nil
        let resumeAt = scenePhase == .active && dragStart == nil ? resumeScrollAt : nil
        // 大きさは与えられた場所に合わせ、行の並びはその上に重ねる（並びの高さで、下の操作を押し出さないように）
        Color.clear.overlay(alignment: .top) { stack(scroll: scroll, anchorIndex: anchorIndex) }
        .contentShape(Rectangle())
        .clipped()
        .coordinateSpace(.named(viewport))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewHeight = $0 }
        .simultaneousGesture(drag(scroll: scroll))
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                   .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .onAppear {
            current = timeline.currentLine(heardMs: heardMs, previous: nil)
            activeIDs = timeline.activeLines(heardMs: heardMs, current: current)
            anchorID = current?.id
        }
        .onChange(of: LyricsOutputTiming.shared.milliseconds) {
            current = timeline.currentLine(heardMs: heardMs, previous: nil)
            activeIDs = timeline.activeLines(heardMs: heardMs, current: current)
            if !isHolding { anchorID = current?.id }
        }
        .task(id: tick) {
            guard let tick else { return }
            LyricsOutputTiming.shared.refreshIfNeeded()
            // 高さを測り終え、開く動き（0.4秒ほど）が終わってから動かし始める
            if !ready {
                do { try await Task.sleep(for: .milliseconds(450)) }
                catch { return }
                ready = true
            }
            var firstUpdate = true
            while !Task.isCancelled {
                LyricsOutputTiming.shared.refreshIfNeeded()
                let position = tick.pausedPosition ?? heardMs
                let now = tick.timeline.currentLine(heardMs: position, previous: firstUpdate ? nil : current)
                firstUpdate = false
                let active = tick.timeline.activeLines(heardMs: position, current: now)
                if current != now || activeIDs != active {
                    withAnimation(Self.lineSpring) {
                        if current != now {
                            current = now
                            if !isHolding { anchorID = now?.id }
                        }
                        if activeIDs != active { activeIDs = active }
                    }
                }
                guard tick.pausedPosition == nil else { return }
                try? await Task.sleep(for: tick.timeline.updateDelay(after: position))
            }
        }
        .task(id: resumeAt) {
            guard let resumeAt else { return }
            do { try await ContinuousClock().sleep(until: resumeAt, tolerance: .milliseconds(50)) }
            catch { return }
            guard !Task.isCancelled, dragStart == nil, resumeScrollAt == resumeAt else { return }
            withAnimation(Self.lineSpring) {
                resumeScrollAt = nil
                anchorID = current?.id
                manualScroll.offset = 0
            }
        }
    }

    /// 行の並び。行ごとに、送る量だけずらす
    private func stack(scroll: CGFloat, anchorIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: Self.topInset)
            ForEach(lines) { line in
                let index = timeline.index(of: line.id) ?? 0
                row(line)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[line.id] = $0 }
                    .offset(y: -scroll)
                    // 今の行より上はすぐ、下の行ほど少しずつ遅れて動く（波のように追いかける）。
                    // 波にするのは基準の行が変わったときだけ。場所の高さや行の高さが変わっただけのとき
                    // （歌詞タブを開く途中など）は、行ごとにばねで揺らさずにそのまま合わせる
                    .animation(ready && !reduceMotion ? Self.lineSpring.delay(delay(index, anchor: anchorIndex)) : nil,
                               value: anchorID)
            }
        }
        .padding(.horizontal, 28)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stackHeight = $0 }
        .modifier(LyricManualScrollOffset(scroll: manualScroll))
    }

    /// 行ごとの遅れ。基準の行の1つ上から下へ、行ごとに少しずつ
    private func delay(_ index: Int, anchor: Int) -> Double {
        min(Double(max(index - anchor + 1, 0)) * Self.stagger, Self.maxStagger)
    }

    /// 指で送る。端を越えると引っ張られる。離すと勢いで少し進んで止まる
    private func drag(scroll: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                manualScroll.lastDragActivity = .now
                let start = dragStart ?? manualScroll.offset
                if dragStart == nil {
                    dragStart = start
                    resumeScrollAt = nil
                }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    manualScroll.offset = rubberBand(start + value.translation.height, scroll: scroll)
                }
            }
            .onEnded { value in
                manualScroll.lastDragActivity = .now
                let start = dragStart ?? manualScroll.offset
                dragStart = nil
                resumeScrollAt = .now + .seconds(Self.manualScrollHold)
                let flung = start + value.predictedEndTranslation.height
                withAnimation(.spring(response: 0.55, dampingFraction: 1)) {
                    manualScroll.offset = clamp(flung, scroll: scroll)
                }
            }
    }

    /// 送れる範囲（いちばん上の行を基準の高さより下へは、いちばん下の行を画面の真ん中より上へは送らない）
    private func range(scroll: CGFloat) -> ClosedRange<CGFloat> {
        let lowest = scroll - (stackHeight - viewHeight * 0.5)
        let highest = scroll + viewHeight * Self.anchor
        return min(lowest, highest)...highest
    }

    private func clamp(_ value: CGFloat, scroll: CGFloat) -> CGFloat {
        let range = range(scroll: scroll)
        return min(max(value, range.lowerBound), range.upperBound)
    }

    private func rubberBand(_ value: CGFloat, scroll: CGFloat) -> CGFloat {
        let range = range(scroll: scroll)
        if value > range.upperBound { return range.upperBound + (value - range.upperBound) * 0.3 }
        if value < range.lowerBound { return range.lowerBound + (value - range.lowerBound) * 0.3 }
        return value
    }

    private var sweepInterval: Double { reduceMotion ? 1 / 30 : 1 / 60 }

    @ViewBuilder
    private func row(_ line: LyricLine) -> some View {
        let active = activeIDs.contains(line.id)
        let distance = active ? 0 : abs((current?.id ?? 0) - line.id)
        if line.isInterlude {
            // 間奏の間だけ「…」を出す（それ以外は場所を取らない）
            Group {
                if active {
                    LyricViewportTimeline(interval: 1 / 30, animates: scenePhase == .active && isPlaying,
                                          viewport: viewport, viewportHeight: viewHeight) { date in
                        InterludeDots(progress: timeline.progress(line, heardMs: heardMs),
                                      date: date, isPlaying: isPlaying && !reduceMotion)
                    }
                    .padding(.vertical, 14)
                    .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .leading)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let timing = timeline.glyphTiming(for: line)
            Button {
                // 送っている途中・送り終えて指を離した直後は、行のタップにしない（スクロールで曲が飛ばないように）。
                // 行はボタンで、送る動きは並び全体で同時に受けているので、指を離すと指の下の行も押されたことになる
                guard dragStart == nil,
                      Date().timeIntervalSince(manualScroll.lastDragActivity) > Self.tapAfterDragGuard else { return }
                // タップした行へすぐ送る（指で送っていた分は戻す）
                withAnimation(Self.lineSpring) {
                    resumeScrollAt = nil
                    anchorID = current?.id
                    manualScroll.offset = 0
                }
                onSeek(line.ms)
            } label: {
                // 今の行もほかの行も同じ作りで描く（作りが変わると、行が変わる瞬間に文字の並びがずれる）。
                // ほかの行は塗り終わった形を薄くして出すので、今の行の未だの所の薄さとそろい、入れ替わりがつながる
                // デュエットの2人目の行は右に寄せる。後ろで重ねて歌う声は、今の行の間だけ下に小さく出す（ミュージックアプリと同じ）
                let edge: HorizontalAlignment = line.isSecondVoice ? .trailing : .leading
                VStack(alignment: edge, spacing: 6) {
                    let showsBackground = active && !line.background.isEmpty
                    let tracksPosition = active && swept && (timing.hasWordTiming || (showsBackground && timing.hasBackgroundWordTiming))
                    LyricViewportTimeline(interval: sweepInterval, animates: scenePhase == .active && isPlaying && tracksPosition,
                                          viewport: viewport, viewportHeight: viewHeight) { _ in
                        // 主旋律と後ろの声を同じ再生位置で描く。
                        let position = tracksPosition ? heardMs : 0
                        VStack(alignment: edge, spacing: 6) {
                            LyricSweepText(line: line, styles: timing.glyphs(heardMs: position, active: active, swept: swept),
                                           activeness: active ? 1 : 0)
                                .font(.system(size: 30, weight: .bold, design: .default))
                            if showsBackground {
                                LyricSweepText(text: line.background, styles: timing.backgroundGlyphs(heardMs: position, swept: swept))
                                    .font(.system(size: 21, weight: .bold, design: .default))
                                    .transition(.opacity.combined(with: .scale(scale: 0.9,
                                                                              anchor: line.isSecondVoice ? .topTrailing : .topLeading)))
                            }
                        }
                    }
                    // 読み・訳（ミュージックアプリと同じく、行の下に小さく）
                    if showsTransliteration, let reading = line.transliteration, !reading.isEmpty {
                        Text(reading)
                            .font(.system(size: 19, weight: .semibold, design: .default))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    if showsTranslation, let translation = line.translation, !translation.isEmpty {
                        Text(translation)
                            .font(.system(size: 19, weight: .semibold, design: .default))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .multilineTextAlignment(line.isSecondVoice ? .trailing : .leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: line.isSecondVoice ? .trailing : .leading)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(LyricRowButtonStyle())
            .opacity(active ? 1 : 0.35)
            // 今の行から離れるほど少しぼかす（指で送っている間は読めるように外す）
            .blur(radius: isHolding || reduceMotion ? 0 : min(CGFloat(distance), 3) * 0.9)
            .scaleEffect(active ? 1 : 0.97, anchor: line.isSecondVoice ? .trailing : .leading)
            .animation(Self.lineSpring, value: active)
            .animation(Self.lineSpring, value: isHolding)
            .accessibilityLabel(line.text)
            .accessibilityHint("この行から再生")
        }
    }
}

/// 画面外では文字の描画だけを止め、歌詞の時刻判定やスクロールの状態は親で保つ。
private struct LyricViewportTimeline<Content: View>: View {
    let interval: Double
    let animates: Bool
    let viewport: Namespace.ID
    let viewportHeight: CGFloat
    @ViewBuilder let content: (Date) -> Content
    @State private var isVisible = false

    var body: some View {
        TimelineView(.animation(minimumInterval: interval, paused: !animates || !isVisible)) {
            content($0.date)
        }
        .background {
            if animates {
                Color.clear
                    .onGeometryChange(for: Bool.self) { proxy in
                        let frame = proxy.frame(in: .named(viewport))
                        // 文字の浮きや光が画面端に残る分も含める。
                        return viewportHeight > 0 && frame.maxY > -24 && frame.minY < viewportHeight + 24
                    } action: { isVisible = $0 }
                    .accessibilityHidden(true)
            }
        }
    }
}

@Observable
private final class LyricManualScroll {
    var offset: CGFloat = 0
    // 送り終えた直後の指が、歌詞のタップとして扱われるのを防ぐ。
    @ObservationIgnored var lastDragActivity: Date = .distantPast
}

/// 指に追従するオフセットは、この修飾子だけが監視する。
private struct LyricManualScrollOffset: ViewModifier {
    let scroll: LyricManualScroll

    func body(content: Content) -> some View {
        content.offset(y: scroll.offset)
    }
}

/// 歌詞の行のボタン。押している間だけ後ろをうっすら明るくする
private struct LyricRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.white.opacity(configuration.isPressed ? 0.1 : 0))
                    .padding(.horizontal, -12)
            }
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// 歌詞を探している間に、歌詞と同じ場所に出す。歌詞と同じ書体で、まだ塗られていない文字の薄さにして、ゆっくり明滅させる
struct LyricsLoadingLabel: View {
    @Environment(\.reducesMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Text("歌詞を読み込み中…")
            .font(.system(.headline, design: .default).weight(.bold))
            .foregroundStyle(.white.opacity(dim ? 0.3 : 0.55))
            .shadow(color: .black.opacity(0.55), radius: 8)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}

extension AnyTransition {
    /// 歌詞の入れ替わりと同じ、その場でぼかしながら出入りする動き
    /// 消える行は早めに消す。行の入れ替わりでは、後ろのガラスがすぐ新しい行の大きさへ縮み始めるので、
    /// 長い行から短い行に変わるとき、消えかけの長い行がガラスからはみ出して見えないように
    static var lyricSwap: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: LyricFade(blur: 6, scale: 1.03, opacity: 0),
                                 identity: LyricFade(blur: 0, scale: 1, opacity: 1)),
            removal: .modifier(active: LyricFade(blur: 6, scale: 0.92, opacity: 0),
                               identity: LyricFade(blur: 0, scale: 1, opacity: 1))
                .animation(.easeOut(duration: 0.2)))
    }
}

/// 歌詞の入れ替わり（ぼかし・拡大縮小・透明度）
private struct LyricFade: ViewModifier {
    let blur: CGFloat
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: blur)
            .scaleEffect(scale)
            .opacity(opacity)
    }
}

/// 前奏・間奏の「…」。次の歌い出しまでの時間に合わせて、点が1つずつ明るくなる。
/// 点の並びはゆっくり大きくなったり小さくなったりする（ミュージックアプリの間奏と同じ雰囲気）
private struct InterludeDots: View {
    let progress: CGFloat
    let date: Date
    let isPlaying: Bool

    var body: some View {
        let breath = isPlaying ? 1 + 0.08 * sin(date.timeIntervalSinceReferenceDate * 2.4) : 1
        // 歌い出しの直前は、点の並びが少し大きくなりながら消えていく（ミュージックアプリと同じ）
        let ending = min(max((progress - 0.88) / 0.12, 0), 1)
        HStack(spacing: 9) {
            ForEach(0..<3, id: \.self) { index in
                let lit = min(max(progress * 3 - CGFloat(index), 0), 1)
                Circle()
                    .fill(.white.opacity(0.3 + 0.7 * lit))
                    .frame(width: 9, height: 9)
                    .scaleEffect(0.85 + 0.15 * lit)
            }
        }
        .scaleEffect(breath * (1 + 0.2 * ending))
        .opacity(1 - 0.85 * ending)
        // 歌詞の行と同じ高さを取る（入れ替わりで高さが変わらないように）
        .frame(height: 22)
    }
}
