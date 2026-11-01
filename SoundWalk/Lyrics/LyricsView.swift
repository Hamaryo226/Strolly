import AVFoundation
import SoundWalkCore
import SwiftUI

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
    let lines: [LyricLine]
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
    @Environment(\.reducesMotion) private var reduceMotion
    @AppStorage(LyricsSettings.sweepKey) private var swept = true

    private var transition: AnyTransition {
        reduceMotion ? .opacity : .lyricSwap
    }

    private var heardMs: Int { positionMs() - Self.outputLatencyMs }

    var body: some View {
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
            guard let line = current ?? lines.first, !line.text.isEmpty else { return "間奏" }
            return line.background.isEmpty ? line.text : "\(line.text)（\(line.background)）"
        }())
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
            // イヤホン接続で補正が増えたときは、再生位置の揺れを抑える「前の行を保つ」判定を持ち越さない。
            current = LyricSweep.currentLine(in: lines, heardMs: heardMs, previous: nil)
        }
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

    private var shownLine: LyricLine? { current ?? lines.first }

    /// 今の行（行ごとに作り直し、ZStack の中で重ねて出入りさせる）。
    /// showsBackground が true なら、後ろで重ねて歌う声を本文の下に小さく添える（ミュージックアプリと同じ）
    private func mainLine(showsBackground: Bool) -> some View {
        ZStack {
            if let line = shownLine {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !isPlaying || current == nil)) { context in
                    let active = current?.id == line.id
                    if line.isInterlude {
                        let progress = active || current == nil ? LyricSweep.progress(line, in: lines, heardMs: heardMs) : 0
                        InterludeDots(progress: progress, date: context.date, isPlaying: isPlaying && !reduceMotion)
                    } else {
                        VStack(spacing: 2) {
                            LyricSweepText(line: line, styles: LyricSweep.glyphs(line, in: lines, heardMs: heardMs,
                                                                                 active: active, swept: swept))
                                .font(font)
                                .lineLimit(lineLimit)
                            if showsBackground, !line.background.isEmpty {
                                backgroundText(line, active: active)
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
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !isPlaying || current == nil)) { _ in
                backgroundText(line, active: current?.id == line.id)
                    .lyricTextStyle()
            }
            .id(line.id)
            .transition(transition)
        }
    }

    private func backgroundText(_ line: LyricLine, active: Bool) -> some View {
        LyricSweepText(text: line.background,
                       styles: active ? LyricSweep.backgroundGlyphs(line, heardMs: heardMs, swept: swept)
                                      : Array(repeating: LyricGlyphStyle(), count: line.background.count))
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
    /// 取得元の単語時刻から作った`LyricLine.spans`に合わせる。
    /// swept が false なら、塗り進めずに今の行全体を白にする（設定の「歌詞を塗り進める」）。
    /// 行ごとの時刻しかない歌詞も、取得元を問わず同じ。
    static func brightness(_ line: LyricLine, in lines: [LyricLine], heardMs: Int, active: Bool,
                           swept: Bool = true) -> [CGFloat] {
        let count = line.text.count
        guard active else { return Array(repeating: 0, count: count) }
        guard swept, line.hasWordTiming else { return Array(repeating: 1, count: count) }
        let spans = line.spans
        let ms = Double(heardMs + sweepLeadMs)
        return spans.map { CGFloat($0.progress(at: ms)) }
    }

    /// 単語・音節ごとの塗りは、歌よりこれだけ先に進める（ミリ秒）。歌い出しちょうどに塗り始めると、
    /// 先端の柔らかい境目が文字の外から入ってくる分と、目が動きに気づくまでの分だけ、塗りが歌より遅れて見える
    static let sweepLeadMs = 150

    /// 歌い終わりから次の行までがこれより短ければ、次の行が明るくなるまで今の行を明るいままにする（ミリ秒）
    static let holdGapMs = 1000

    /// 今明るくしている行（画面いっぱいの歌詞）。ミュージックアプリと同じく、行の歌い始め（の leadMs 前）から
    /// 歌い終わりまで。デュエットで重ねて歌う行は一緒に明るくする。歌い終わりから次の行まで短ければ、
    /// 次の行が明るくなるまで明るいまま。間奏の行は、今の行（currentLine）が間奏のときだけ
    static func activeLines(in lines: [LyricLine], heardMs: Int, current: LyricLine?) -> Set<Int> {
        var result = Set<Int>()
        if let current, current.isInterlude { result.insert(current.id) }
        let ahead = heardMs + LyricsLine.leadMs
        for (index, line) in lines.enumerated() where !line.isInterlude {
            guard line.ms <= ahead else { break }
            let next = lines[(index + 1)...].first { !$0.isInterlude }?.ms
            var end = line.endMs ?? next ?? line.ms + 6000
            if let next, next - end < holdGapMs { end = max(end, next - LyricsLine.leadMs) }
            if heardMs < end { result.insert(line.id) }
        }
        // 時刻のずれで1行も当たらないときは、今の行を明るくしておく（歌い終わりと次の行の間が長いときは消す）
        if result.isEmpty, let current, let end = current.endMs, heardMs < end { result.insert(current.id) }
        return result
    }

    /// 長く伸ばして歌う単語を光らせる長さ（ミリ秒）と、光らせる単語の長さの上限（英字・かな漢字）
    static let emphasisMinMs: Double = 1000
    static let emphasisMaxLatin = 7
    static let emphasisMaxOther = 3

    /// 文字ごとの描き方（塗り・浮き・光）。ミュージックアプリと同じく:
    /// - 塗り（`brightness`）。行ごとの時刻しかない Apple Music の歌詞は、行全体を一度に明るくする
    /// - 塗られた文字は少し浮く（塗りの進みに合わせて）。行が終わると、ばねで元の高さへ戻る（`LyricSweepText`）
    /// - 音節ごとの時刻が分かる行では、長く伸ばして歌う単語（1秒以上）を、伸ばしている間だけ光らせて少し大きくする。
    ///   単語の中の文字は、少しずつ遅れて波のように光る
    static func glyphs(_ line: LyricLine, in lines: [LyricLine], heardMs: Int, active: Bool,
                       swept: Bool = true) -> [LyricGlyphStyle] {
        let fill = brightness(line, in: lines, heardMs: heardMs, active: active, swept: swept)
        // 今の行でなければ、浮いた形で止めておく（行が終わるとき、浮きの効きをばねで0にして下ろす）
        let animatesWords = swept && line.hasWordTiming
        guard active else { return fill.map { _ in LyricGlyphStyle(fill: 1, lift: animatesWords ? 1 : 0) } }
        guard animatesWords else { return fill.map { LyricGlyphStyle(fill: $0) } }
        var styles = fill.map { LyricGlyphStyle(fill: $0, lift: $0 * (2 - $0)) }
        guard line.isSyllableTimed, line.spans.count == styles.count else { return styles }
        let ms = Double(heardMs + sweepLeadMs)
        for group in emphasisGroups(line) {
            let duration = group.end - group.start
            let amplitude = min(0.55 + (duration - emphasisMinMs) / 2500, 1)
            let count = group.range.count
            for (offset, index) in group.range.enumerated() {
                // 文字ごとに少しずつ遅らせ、単語を歌い終えるときに光り終える
                let delay = duration * 0.3 * Double(offset) / Double(max(count - 1, 1))
                let x = (ms - group.start - delay) / (duration * 0.7)
                guard x > 0, x < 1 else { continue }
                styles[index].glow = CGFloat(amplitude * sin(.pi * x))
            }
        }
        return styles
    }

    /// 光らせる単語（文字の範囲と、歌い始め・歌い終わり）。英字は空白までを1語（音節をまとめる）、
    /// かな・漢字などは音節ごとを1語とする。長く伸ばす短い単語だけ
    static func emphasisGroups(_ line: LyricLine) -> [(range: Range<Int>, start: Double, end: Double)] {
        let characters = Array(line.text)
        guard line.syllables.count == characters.count, line.spans.count == characters.count else { return [] }
        func isLatin(_ character: Character) -> Bool {
            (character.isLetter || character.isNumber) && (character.unicodeScalars.first?.value ?? 0) < 0x0250
        }
        var ranges: [Range<Int>] = []
        var begin: Int?
        for index in characters.indices {
            let character = characters[index]
            if LyricTiming.isSilent(character) || line.syllables[index] < 0 {
                if let start = begin { ranges.append(start..<index) }
                begin = nil
                continue
            }
            if let start = begin {
                let sameWord = isLatin(character) && isLatin(characters[index - 1])
                if !sameWord, line.syllables[index] != line.syllables[index - 1] {
                    ranges.append(start..<index)
                    begin = index
                }
            } else {
                begin = index
            }
        }
        if let start = begin { ranges.append(start..<characters.count) }
        return ranges.compactMap { range in
            let latin = range.allSatisfy { isLatin(characters[$0]) }
            guard range.count <= (latin ? emphasisMaxLatin : emphasisMaxOther),
                  let start = range.map({ line.spans[$0].start }).min(),
                  let end = range.map({ line.spans[$0].end }).max(),
                  end - start >= emphasisMinMs else { return nil }
            return (range, start, end)
        }
    }

    /// 後ろで重ねて歌う声の文字ごとの描き方（塗りと浮き）
    static func backgroundGlyphs(_ line: LyricLine, heardMs: Int, swept: Bool = true) -> [LyricGlyphStyle] {
        let animatesWords = swept && line.hasBackgroundWordTiming
        return backgroundBrightness(line, heardMs: heardMs, swept: swept)
            .map { LyricGlyphStyle(fill: $0, lift: animatesWords ? $0 * (2 - $0) : 0) }
    }

    /// 後ろで重ねて歌う声の塗りの進み（今の行の間だけ出すので、いつも今の行として塗る）
    static func backgroundBrightness(_ line: LyricLine, heardMs: Int, swept: Bool = true) -> [CGFloat] {
        let count = line.background.count
        guard swept, line.hasBackgroundWordTiming else { return Array(repeating: 1, count: count) }
        return line.backgroundSpans.map { CGFloat($0.progress(at: Double(heardMs + sweepLeadMs))) }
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

/// 1文字の描き方。fill は塗りの進み（0...1）、lift は浮き（0...1）、glow は長く伸ばす単語の光（0...1）
struct LyricGlyphStyle: Hashable {
    var fill: CGFloat = 0
    var lift: CGFloat = 0
    var glow: CGFloat = 0

    /// 描き直しを減らすため、細かい違いはまとめる
    var rounded: LyricGlyphStyle {
        LyricGlyphStyle(fill: (fill * 100).rounded() / 100, lift: (lift * 100).rounded() / 100, glow: (glow * 100).rounded() / 100)
    }

    /// 文字ごとに描く必要がある（塗りの途中・浮きの途中・光っている）
    var isMoving: Bool { (fill > 0 && fill < 1) || (lift > 0 && lift < 1) || glow > 0 }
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
    let styles: [LyricGlyphStyle]
    var dim: Double = 0.35
    /// 浮き・光の効き。今の行で1。行が終わるときに0にすると、ばねで元の高さへ下りる
    var activeness: Double = 1

    init(line: LyricLine, styles: [LyricGlyphStyle], dim: Double = 0.35, activeness: Double = 1) {
        text = line.text
        self.styles = styles
        self.dim = dim
        self.activeness = activeness
    }

    init(text: String, styles: [LyricGlyphStyle], dim: Double = 0.35, activeness: Double = 1) {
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
            Text(LyricSweep.text(LyricLine(id: 0, ms: 0, text: text), brightness: styles.map(\.fill), dim: dim))
        }
    }

    /// 描き方が同じ文字をまとめて、印を付けた文字のつながりにする（塗り終わり・未だの所は長くまとまる）
    private var segments: Text {
        var result = Text(verbatim: "")
        var buffer = ""
        var current: LyricGlyphStyle?
        func flush() {
            guard !buffer.isEmpty, let style = current else { return }
            result = result + Text(verbatim: buffer).customAttribute(LyricGlyph(style: style))
            buffer = ""
        }
        for (index, character) in text.enumerated() {
            let style = (index < styles.count ? styles[index] : LyricGlyphStyle()).rounded
            // 動いている文字は1文字ずつ（それぞれの形の中で先端・浮き・光を描く）
            if style.isMoving || style != current { flush() }
            current = style
            buffer.append(character)
            if style.isMoving { flush() }
        }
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
/// - 明るくするのは、行の歌い始めから歌い終わりまで（`LyricSweep.activeLines`）。デュエットで重ねて歌う行は一緒に明るくする
/// - 塗られた文字は少し浮き、長く伸ばす単語は光る（`LyricSweep.glyphs`）。行が終わると、ばねで元の高さへ戻る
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
    let lines: [LyricLine]
    let isPlaying: Bool
    let positionMs: () -> Int
    var onSeek: (Int) -> Void = { _ in }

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
    @State private var viewHeight: CGFloat = 0
    /// 指で送った量（下へ送ると正）
    @State private var manual: CGFloat = 0
    @State private var dragStart: CGFloat?
    @State private var lastManualScroll: Date?
    /// 指で送る動きを最後に受けた時刻。送り終えて指を離したときに、指の下の行のタップとして扱わないために使う
    @State private var lastDragActivity: Date = .distantPast
    /// 行の高さを測り終え、開く動き（プレイヤーの歌詞タブへの切り替え）が終わるまでは動かさない。
    /// 開く途中で行が変わっても、切り替えの動きと行の動きが重ならないように
    @State private var ready = false
    @Environment(\.reducesMotion) private var reduceMotion
    @AppStorage(LyricsSettings.sweepKey) private var swept = true
    @AppStorage(LyricsSettings.translationKey) private var showsTranslation = true
    @AppStorage(LyricsSettings.transliterationKey) private var showsTransliteration = false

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
            activeIDs = LyricSweep.activeLines(in: lines, heardMs: heardMs, current: current)
            anchorID = current?.id
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
            current = LyricSweep.currentLine(in: lines, heardMs: heardMs, previous: nil)
            activeIDs = LyricSweep.activeLines(in: lines, heardMs: heardMs, current: current)
            if !isHolding { anchorID = current?.id }
        }
        .task(id: lines) {
            // 高さを測り終え、開く動き（0.4秒ほど）が終わってから動かし始める
            try? await Task.sleep(for: .milliseconds(450))
            ready = true
            while !Task.isCancelled {
                let now = LyricSweep.currentLine(in: lines, heardMs: heardMs, previous: current)
                if now != current {
                    withAnimation(Self.lineSpring) {
                        current = now
                        if !isHolding { anchorID = now?.id }
                    }
                }
                let active = LyricSweep.activeLines(in: lines, heardMs: heardMs, current: now)
                if active != activeIDs {
                    withAnimation(Self.lineSpring) { activeIDs = active }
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
                    // 今の行より上はすぐ、下の行ほど少しずつ遅れて動く（波のように追いかける）。
                    // 波にするのは基準の行が変わったときだけ。場所の高さや行の高さが変わっただけのとき
                    // （歌詞タブを開く途中など）は、行ごとにばねで揺らさずにそのまま合わせる
                    .animation(ready && !reduceMotion ? Self.lineSpring.delay(delay(index, anchor: anchorIndex)) : nil,
                               value: anchorID)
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
                lastDragActivity = Date()
                let start = dragStart ?? manual
                if dragStart == nil { dragStart = start }
                lastManualScroll = Date()
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { manual = rubberBand(start + value.translation.height, scroll: scroll) }
            }
            .onEnded { value in
                lastDragActivity = Date()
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

    private var sweepInterval: Double { reduceMotion ? 1 / 30 : 1 / 60 }

    @ViewBuilder
    private func row(_ line: LyricLine) -> some View {
        let active = activeIDs.contains(line.id)
        let distance = active ? 0 : abs((current?.id ?? 0) - line.id)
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
                // 送っている途中・送り終えて指を離した直後は、行のタップにしない（スクロールで曲が飛ばないように）。
                // 行はボタンで、送る動きは並び全体で同時に受けているので、指を離すと指の下の行も押されたことになる
                guard dragStart == nil, Date().timeIntervalSince(lastDragActivity) > Self.tapAfterDragGuard else { return }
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
                    // 動きを控えめにするとき（低電力モードなど）は、塗りの描き直しを1秒30回に落とす
                    TimelineView(.animation(minimumInterval: sweepInterval, paused: !(active && isPlaying))) { _ in
                        LyricSweepText(line: line,
                                       styles: LyricSweep.glyphs(line, in: lines, heardMs: heardMs, active: active, swept: swept),
                                       activeness: active ? 1 : 0)
                    }
                    .font(.system(size: 30, weight: .bold, design: .default))
                    if active, !line.background.isEmpty {
                        TimelineView(.animation(minimumInterval: sweepInterval, paused: !isPlaying)) { _ in
                            LyricSweepText(text: line.background,
                                           styles: LyricSweep.backgroundGlyphs(line, heardMs: heardMs, swept: swept))
                        }
                        .font(.system(size: 21, weight: .bold, design: .default))
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: line.isSecondVoice ? .topTrailing : .topLeading)))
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
