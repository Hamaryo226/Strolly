import SwiftUI

/// 今歌っている1行だけを出す（ジャケットが背景に溶けていく所に重ねる）。曲名と見間違えないよう、見た目を変えている:
/// - 中央揃え。入りきらなければ折り返す
/// - 薄い文字を白く塗り進める（カラオケのように）。文字（単語）ごとの時刻が分かる歌詞は歌に合わせ、
///   分からなければ、文字の読みの長さ（日本語はおおよその拍、英語などは音節）に合わせて割り振る（`LyricTiming`）。
///   塗りの先端は、文字の途中まで柔らかい境目で塗る（`LyricSweepText`）
/// - 入りきらなければ折り返す（lineLimit が nil なら行の数を限らない）
/// - 少し小さく、丸みのある書体
/// - 前奏・間奏の間は「…」の3つの点を出し、次の歌い出しまでの時間に合わせて1つずつ明るくする（点の並びはゆっくり呼吸する）
/// 行が変わると、ミュージックアプリと同じく、その場でぼかしながら少し縮んで消え、次の行がぼけた所から浮かび上がる
struct LyricsLine: View {
    let lines: [LyricLine]
    let isPlaying: Bool
    /// 今の曲内位置（ミリ秒）
    let positionMs: () -> Int
    var font: Font = .system(.headline, design: .rounded).weight(.bold)
    var lineLimit: Int? = 3

    /// 実際に聞こえるまでの遅れ（ミリ秒）。再生位置は iPhone の中で直に読むので、音の出口（イヤホンなど）の遅れの分だけ
    /// 歌詞を遅らせる（遅らせないと、次の行がフライングして見える）
    static var outputLatencyMs: Int { AppleMusicCatalog.outputLatencyMs }
    /// 次の行は歌い出しの少し前に出す。入れ替わりのぼかしが晴れるのに時間がかかるので、
    /// ちょうどに切り替えると、読めるようになるのが歌い出しより遅れる（塗りは歌い出しから）
    static let leadMs = 350
    /// 塗りは、次の行への切り替えが始まるこれだけ前に塗り終える（ミリ秒）
    static let finishMarginMs = 150
    /// 再生位置を取り直したとき、少しだけ戻ることがある。この程度の戻りでは前の行に戻さない（ミリ秒）
    static let backwardTolerance = 2000

    @State private var current: LyricLine?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(LyricsSettings.sweepKey) private var swept = true

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .lyricSwap
    }

    private var heardMs: Int { positionMs() - Self.outputLatencyMs }

    var body: some View {
        // その場で入れ替える（行ごとに作り直し、ZStack の中で重ねて出入りさせる）
        ZStack {
            if let line = current ?? lines.first {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !isPlaying || current == nil)) { context in
                    let active = current?.id == line.id
                    if line.isInterlude {
                        let progress = active || current == nil ? LyricSweep.progress(line, in: lines, heardMs: heardMs) : 0
                        InterludeDots(progress: progress, date: context.date, isPlaying: isPlaying && !reduceMotion)
                    } else {
                        LyricSweepText(line: line, fill: LyricSweep.brightness(line, in: lines, heardMs: heardMs,
                                                                               active: active, swept: swept))
                            .font(font)
                            .multilineTextAlignment(.center)
                            .lineLimit(lineLimit)
                            .fixedSize(horizontal: false, vertical: true)
                            // ジャケットの上に重ねても読めるように、文字の形に沿った柔らかい影
                            .shadow(color: .black.opacity(0.55), radius: 8)
                    }
                }
                .id(line.id)
                .transition(transition)
            }
        }
        // 横幅は文字に合わせる（後ろに敷くガラスが、文字に沿うように）
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("歌詞")
        .accessibilityValue({ let text = (current ?? lines.first)?.text ?? ""; return text.isEmpty ? "間奏" : text }())
        .task(id: lines) {
            while !Task.isCancelled {
                let now = LyricSweep.currentLine(in: lines, heardMs: heardMs, previous: current)
                if now != current {
                    withAnimation(.spring(duration: 0.45, bounce: 0)) { current = now }
                }
                try? await Task.sleep(for: .milliseconds(isPlaying ? 100 : 500))
            }
        }
    }
}

/// 歌詞の行の切り替えと塗り（1行の表示と、画面いっぱいの表示で共通）
enum LyricSweep {
    /// 次の行（なければ曲の終わり代わりに6秒後）
    static func nextMs(after line: LyricLine, in lines: [LyricLine]) -> Int {
        lines.first { $0.ms > line.ms }?.ms ?? line.ms + 6000
    }

    /// 塗り終える時刻。次の行への切り替え（歌い出しの leadMs 前）が始まる前に終える。
    /// 次の行が今の行の歌い終わりより前に始まる（追い越す）ときも、その手前で終える
    static func deadline(_ line: LyricLine, in lines: [LyricLine]) -> Int {
        max(line.ms + 1, nextMs(after: line, in: lines) - LyricsLine.leadMs - LyricsLine.finishMarginMs)
    }

    /// 今の行。次の行は歌い出しの leadMs 前に出す。
    /// 少しだけ戻った（再生位置の取り直しの揺れ）なら、前の行には戻さない。大きく戻ったときはシーク・頭出し
    static func currentLine(in lines: [LyricLine], heardMs: Int, previous: LyricLine?) -> LyricLine? {
        let ms = heardMs + LyricsLine.leadMs
        let now = lines.last { $0.ms <= ms }
        if let previous, let now, now.ms < previous.ms, previous.ms - ms < LyricsLine.backwardTolerance { return previous }
        return now
    }

    /// 行の始まりから塗り終える時刻までの進み（0...1）
    static func progress(_ line: LyricLine, in lines: [LyricLine], heardMs: Int) -> CGFloat {
        let span = max(deadline(line, in: lines) - line.ms, 1)
        return min(max(CGFloat(heardMs - line.ms) / CGFloat(span), 0), 1)
    }

    /// 文字ごとの塗りの進み（0...1）。今の行でなければすべて0。
    /// 文字ごとの塗りの時刻（`LyricLine.spans`。単語の時刻か、読みの長さで割り振ったもの）に合わせる。
    /// swept が false なら、塗り進めずに今の行全体を白にする（設定の「歌詞を塗り進める」）
    static func brightness(_ line: LyricLine, in lines: [LyricLine], heardMs: Int, active: Bool,
                           swept: Bool = true) -> [CGFloat] {
        let count = line.text.count
        guard active else { return Array(repeating: 0, count: count) }
        guard swept else { return Array(repeating: 1, count: count) }
        // 時刻を決めずに作った行（見本の歌詞など）は、その場で割り振る
        let spans = line.spans.count == count ? line.spans : LyricsService.spans(for: line, in: lines)
        let ms = Double(heardMs)
        return spans.map { CGFloat($0.progress(at: ms)) }
    }

    /// 後ろで重ねて歌う声の塗りの進み（今の行の間だけ出すので、いつも今の行として塗る）
    static func backgroundBrightness(_ line: LyricLine, heardMs: Int, swept: Bool = true) -> [CGFloat] {
        let count = line.background.count
        guard swept, line.backgroundSpans.count == count else { return Array(repeating: 1, count: count) }
        return line.backgroundSpans.map { CGFloat($0.progress(at: Double(heardMs))) }
    }

    /// 塗り終わった文字は白、先端の文字は途中の明るさ、残りは薄く
    static func text(_ line: LyricLine, brightness: [CGFloat], dim: Double = 0.35) -> AttributedString {
        var result = AttributedString()
        for (index, character) in line.text.enumerated() {
            var piece = AttributedString(String(character))
            let value = index < brightness.count ? brightness[index] : 0
            piece.foregroundColor = Color.white.opacity(dim + (1 - dim) * value)
            result.append(piece)
        }
        return result
    }
}

/// 塗りの進みを持たせる印（文字ごと。塗りを描くときに読む）
private struct LyricFill: TextAttribute {
    var value: CGFloat
}

/// 塗り進める歌詞の文字。iOS 18 からは文字の形の中で塗りの先端を描き、文字の途中まで柔らかい境目で塗る。
/// iOS 17 では文字ごとに明るさを変える（先端の文字は途中の明るさ）
struct LyricSweepText: View {
    let line: LyricLine
    let fill: [CGFloat]
    var dim: Double = 0.35

    var body: some View {
        if #available(iOS 18.0, *) {
            segments
                .foregroundStyle(.white)
                .textRenderer(LyricSweepRenderer(dim: dim))
        } else {
            Text(LyricSweep.text(line, brightness: fill, dim: dim))
        }
    }

    /// 塗りの進みが同じ文字をまとめて、印を付けた文字のつながりにする（塗り終わり・未だの所は長くまとまる）
    private var segments: Text {
        var result = Text(verbatim: "")
        var buffer = ""
        var value: CGFloat = -1
        func flush() {
            guard !buffer.isEmpty else { return }
            result = result + Text(verbatim: buffer).customAttribute(LyricFill(value: value))
            buffer = ""
        }
        for (index, character) in line.text.enumerated() {
            let raw = index < fill.count ? fill[index] : 0
            // 途中の文字は1文字ずつ（それぞれの形の中で先端を描く）
            let partial = raw > 0 && raw < 1
            let next = partial ? (raw * 100).rounded() / 100 : raw
            if partial || next != value { flush() }
            value = next
            buffer.append(character)
            if partial { flush() }
        }
        flush()
        return result
    }
}

/// 塗りの先端を文字の形の中に描く。薄く描いた上に、塗った所まで白を重ねる（境目は柔らかく）
@available(iOS 18.0, *)
private struct LyricSweepRenderer: TextRenderer {
    let dim: Double

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                let value = run[LyricFill.self]?.value ?? 0
                if value >= 1 {
                    context.draw(run)
                    continue
                }
                var faint = context
                faint.opacity = dim
                faint.draw(run)
                guard value > 0 else { continue }
                let rect = run.typographicBounds.rect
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
    }
}

/// 歌詞を画面いっぱいに出す（ミュージックアプリの歌詞の画面と同じ）。
/// - 全部の行を大きな文字で並べ、今の行を画面の上の方に保つ。今の行は塗り進め、ほかの行は薄く、離れるほど少しぼかす
/// - 行が変わると、ミュージックアプリと同じく行ごとに少しずつ遅れて上へ送る（今の行の上はすぐ、下の行ほど遅れて
///   波のように追いかける）。送り・薄さ・ぼかし・大きさは同じばねで動かす
/// - 前奏・間奏は、その間だけ「…」を出す
/// - 指で送れる（離すと勢いで少し進む。端では引っ張られる）。送っている間と、そのあと少しの間は自動で送らず、
///   ぼかしも外す。そのあと今の行へ戻る
/// - 行をタップすると、その行の歌い出しへ移る
///
/// ScrollView の scrollTo では行ごとに遅らせられず、横にも合わせようとして一瞬左へずれることがあったので、
/// 並べた行それぞれを、送る量だけ自分でずらす
struct LyricsFullView: View {
    let lines: [LyricLine]
    let isPlaying: Bool
    let positionMs: () -> Int
    var onSeek: (Int) -> Void = { _ in }

    /// 指で送ったあと、自動で送るのを再開するまでの時間（秒）
    static let manualScrollHold: TimeInterval = 3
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
    /// 送りの基準にしている行（指で送っている間は変えない）
    @State private var anchorID: Int?
    @State private var heights: [Int: CGFloat] = [:]
    @State private var viewHeight: CGFloat = 0
    /// 指で送った量（下へ送ると正）
    @State private var manual: CGFloat = 0
    @State private var dragStart: CGFloat?
    @State private var lastManualScroll: Date?
    /// 行の高さを測り終えるまでは動かさない（開いた瞬間に流れて見えないように）
    @State private var ready = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(LyricsSettings.sweepKey) private var swept = true

    private var heardMs: Int { positionMs() - LyricsLine.outputLatencyMs }

    private var isHolding: Bool { lastManualScroll != nil }

    /// 行の上端（並べた中での位置）
    private func top(of id: Int) -> CGFloat {
        Self.topInset + lines.prefix { $0.id != id }.reduce(0) { $0 + (heights[$1.id] ?? 0) }
    }

    private var contentHeight: CGFloat {
        Self.topInset + lines.reduce(0) { $0 + (heights[$1.id] ?? 0) }
    }

    /// 自動で送る量（基準の行を、画面の上の方に置く）
    private var autoScroll: CGFloat {
        guard let id = anchorID ?? lines.first?.id else { return 0 }
        return top(of: id) - viewHeight * Self.anchor
    }

    private var anchorIndex: Int {
        lines.firstIndex { $0.id == anchorID } ?? 0
    }

    var body: some View {
        let scroll = autoScroll
        let anchorIndex = anchorIndex
        // 大きさは与えられた場所に合わせ、行の並びはその上に重ねる（並びの高さで、下の操作を押し出さないように）
        Color.clear.overlay(alignment: .top) { stack(scroll: scroll, anchorIndex: anchorIndex) }
        .contentShape(Rectangle())
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewHeight = $0 }
        .simultaneousGesture(drag(scroll: scroll))
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                   .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .onAppear {
            current = LyricSweep.currentLine(in: lines, heardMs: heardMs, previous: nil)
            anchorID = current?.id
        }
        .task(id: lines) {
            // 高さを測り終えてから動かし始める
            try? await Task.sleep(for: .milliseconds(150))
            ready = true
            while !Task.isCancelled {
                let now = LyricSweep.currentLine(in: lines, heardMs: heardMs, previous: current)
                if now != current {
                    withAnimation(Self.lineSpring) {
                        current = now
                        if !isHolding { anchorID = now?.id }
                    }
                }
                if let last = lastManualScroll, dragStart == nil, Date().timeIntervalSince(last) >= Self.manualScrollHold {
                    // 指で送ってから少し経ったら、今の行へ戻す
                    withAnimation(Self.lineSpring) {
                        lastManualScroll = nil
                        anchorID = current?.id
                        manual = 0
                    }
                }
                try? await Task.sleep(for: .milliseconds(isPlaying ? 50 : 300))
            }
        }
    }

    /// 行の並び。行ごとに、送る量だけずらす
    private func stack(scroll: CGFloat, anchorIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: Self.topInset)
            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                row(line)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[line.id] = $0 }
                    .offset(y: -scroll)
                    // 今の行より上はすぐ、下の行ほど少しずつ遅れて動く（波のように追いかける）
                    .animation(ready && !reduceMotion ? Self.lineSpring.delay(delay(index, anchor: anchorIndex)) : nil,
                               value: scroll)
            }
        }
        .padding(.horizontal, 28)
        .offset(y: manual)
    }

    /// 行ごとの遅れ。基準の行の1つ上から下へ、行ごとに少しずつ
    private func delay(_ index: Int, anchor: Int) -> Double {
        min(Double(max(index - anchor + 1, 0)) * Self.stagger, Self.maxStagger)
    }

    /// 指で送る。端を越えると引っ張られる。離すと勢いで少し進んで止まる
    private func drag(scroll: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                let start = dragStart ?? manual
                if dragStart == nil { dragStart = start }
                lastManualScroll = Date()
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { manual = rubberBand(start + value.translation.height, scroll: scroll) }
            }
            .onEnded { value in
                let start = dragStart ?? manual
                dragStart = nil
                lastManualScroll = Date()
                let flung = start + value.predictedEndTranslation.height
                withAnimation(.spring(response: 0.55, dampingFraction: 1)) { manual = clamp(flung, scroll: scroll) }
            }
    }

    /// 送れる範囲（いちばん上の行を基準の高さより下へは、いちばん下の行を画面の真ん中より上へは送らない）
    private func range(scroll: CGFloat) -> ClosedRange<CGFloat> {
        let lowest = scroll - (contentHeight - viewHeight * 0.5)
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

    @ViewBuilder
    private func row(_ line: LyricLine) -> some View {
        let active = current?.id == line.id
        let distance = abs((current?.id ?? 0) - line.id)
        if line.isInterlude {
            // 間奏の間だけ「…」を出す（それ以外は場所を取らない）
            Group {
                if active {
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: !isPlaying)) { context in
                        InterludeDots(progress: LyricSweep.progress(line, in: lines, heardMs: heardMs),
                                      date: context.date, isPlaying: isPlaying && !reduceMotion)
                    }
                    .padding(.vertical, 14)
                    .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .leading)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Button {
                // タップした行へすぐ送る（指で送っていた分は戻す）
                withAnimation(Self.lineSpring) {
                    lastManualScroll = nil
                    manual = 0
                }
                onSeek(line.ms)
            } label: {
                // 今の行もほかの行も同じ作りで描く（作りが変わると、行が変わる瞬間に文字の並びがずれる）。
                // ほかの行は塗り終わった形を薄くして出すので、今の行の未だの所の薄さとそろい、入れ替わりがつながる
                // デュエットの2人目の行は右に寄せる。後ろで重ねて歌う声は、今の行の間だけ下に小さく出す（ミュージックアプリと同じ）
                let edge: HorizontalAlignment = line.isSecondVoice ? .trailing : .leading
                VStack(alignment: edge, spacing: 6) {
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: !(active && isPlaying))) { _ in
                        LyricSweepText(line: line,
                                       fill: active ? LyricSweep.brightness(line, in: lines, heardMs: heardMs,
                                                                            active: true, swept: swept)
                                                    : Array(repeating: 1, count: line.text.count))
                    }
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    if active, !line.background.isEmpty {
                        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isPlaying)) { _ in
                            LyricSweepText(line: LyricLine(id: line.id, ms: line.ms, text: line.background),
                                           fill: LyricSweep.backgroundBrightness(line, heardMs: heardMs, swept: swept))
                        }
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: line.isSecondVoice ? .topTrailing : .topLeading)))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Text("歌詞を読み込み中…")
            .font(.system(.headline, design: .rounded).weight(.bold))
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
        HStack(spacing: 9) {
            ForEach(0..<3, id: \.self) { index in
                let lit = min(max(progress * 3 - CGFloat(index), 0), 1)
                Circle()
                    .fill(.white.opacity(0.3 + 0.7 * lit))
                    .frame(width: 9, height: 9)
                    .scaleEffect(0.85 + 0.15 * lit)
            }
        }
        .scaleEffect(breath)
        // 歌詞の行と同じ高さを取る（入れ替わりで高さが変わらないように）
        .frame(height: 22)
    }
}
