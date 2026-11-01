import SwiftUI

/// 曲が変わってジャケットが切り替わったときの動き（Apple Music の広告の、場面が変わるたびに出るガラスを写したもの）。
/// 動画を1コマずつ見て合わせた流れ（t は曲が変わってからの秒）:
/// - 0.11〜: 前のジャケットの真ん中に、透明なシャボン玉がほぼ大きさそのままでふっと現れる（小さな点から広がらない）。
///   中には次のジャケットが見え、左上に白い映り込み。縁は細く、まだ曇らない
/// - 0.16〜: 縁の内側に、薄い膜の虹色（桃・水色・黄）がまだらに浮いて流れる
/// - 0.20〜: 玉が白く曇り、縁の近くに黄・橙と青の色が溜まる。玉の外に、波紋の輪が2つ広がって消える
/// - 0.27〜0.45: 玉が膨らみながら、ジャケット全体を覆う四角へ形を変える
/// - 0.36〜0.50: 曇りが晴れて透明な厚いガラスになる。縁の少し内側にもう1本の線（面取り）があり、その間の絵が曲がる
/// - 0.30〜: 縁で光が分かれる（内側が青・水色、外側が黄・橙・赤）。右上と左下の角がいちばん明るい
/// - 0.95〜1.30: 縁の光が右上と左下の角へ縮みながら消え、ガラスもなくなる（全部で約1.35秒）
///
/// 動き出した時刻からの経過で描くので、途中で画面の向きが変わってジャケットを描き直しても、続きから描く。
/// 時刻が古ければ何も描かない（プレイヤーを開いたとき・向きを変えたときに、もう一度は動かない）
enum ArtworkGlassTransition {
    /// 全体の長さ
    static let duration: Double = 1.35

    /// ある時点の形と見た目
    struct Frame {
        /// ガラスの大きさ（ジャケットの一辺に対する割合。1でジャケット全体）
        var size: CGFloat = 0
        /// 角の丸み（半分の大きさに対する割合。1で円）
        var roundness: CGFloat = 1
        /// 現れ方（玉がふっと見えてくる）
        var appear: Double = 0
        /// 白い曇り
        var frost: Double = 0
        /// 曇りの中の色だまり（黄・橙・青）
        var tint: Double = 0
        /// 玉の左上の白い映り込み
        var specular: Double = 0
        /// 薄い膜の虹色（まだら）
        var iridescence: Double = 0
        /// 波紋の輪の進み（0〜1。nil で出さない）
        var ripple: Double?
        /// 縁で分かれる光（内側が青、外側が赤）
        var dispersion: Double = 0
        /// 分かれた光が角からどこまで広がるか（度）と、角以外の明るさ
        var cornerSpread: Double = 58
        var cornerBase: Double = 0.12
        /// 角の光の向きのずれ（度。ゆっくり回る）
        var cornerTurn: Double = 0
        /// レンズの曲がりの強さ
        var lens: Double = 0
        /// 内側の膨らみ（玉のときは大きい）
        var bulge: Double = 0
        /// 細い縁と面取りの線
        var rim: Double = 0
        /// まだらの虹色の流れ（度）
        var spin: Double = 0

        /// ガラスの光が見えるか（終わったあとは、形は全体のまま光だけ消える）
        var isVisible: Bool {
            size > 0.001 && (rim > 0.001 || frost > 0.001 || dispersion > 0.001 || iridescence > 0.001)
        }
    }

    /// 経過時間 t（秒）の見た目。
    /// endRoundness: 広がりきったときの角の丸み（ジャケットの角に合わせる）
    static func frame(at t: Double, endRoundness: CGFloat) -> Frame {
        var f = Frame()
        // 終わったあとは、次のジャケットを全体に出す
        guard t < duration else { return Frame(size: 1, roundness: endRoundness, appear: 1) }
        guard t >= 0.11 else { return f }
        let appear = ease(t, 0.11, 0.15, out: true)
        let swell = ease(t, 0.15, 0.30)
        let morph = ease(t, 0.27, 0.45)
        let end = 1 - ease(t, 1.05, 1.30)
        f.appear = appear
        // 大きさ: ほぼそのままの大きさで現れ、玉のまま少し膨らみ、全体の四角へ
        let bubble = 0.50 + 0.04 * appear + 0.08 * swell
        f.size = CGFloat(bubble + (1 - bubble) * morph)
        f.roundness = 1 - (1 - endRoundness) * CGFloat(morph)
        f.specular = appear * (1 - ease(t, 0.19, 0.25))
        f.iridescence = ease(t, 0.16, 0.21) * (1 - 0.8 * ease(t, 0.40, 0.55)) * end
        f.frost = 0.62 * ease(t, 0.20, 0.27) * (1 - ease(t, 0.36, 0.50))
        f.tint = ease(t, 0.21, 0.27) * (1 - ease(t, 0.38, 0.50))
        if t >= 0.21, t < 0.37, morph < 0.6 { f.ripple = (t - 0.21) / 0.16 }
        f.dispersion = ease(t, 0.30, 0.42) * end
        f.cornerSpread = 58 - 40 * ease(t, 0.95, 1.25)
        f.cornerBase = 0.12 * (1 - ease(t, 0.90, 1.12))
        f.cornerTurn = -12 + 26 * ease(t, 0.30, 1.30)
        f.lens = appear * end
        f.bulge = 0.24 - 0.19 * morph
        f.rim = appear * end
        f.spin = 110 * (t - 0.11)
        return f
    }

    /// a〜b の間を 0〜1 に（両端を緩やかに。out は出だしを速く）
    private static func ease(_ t: Double, _ a: Double, _ b: Double, out: Bool = false) -> Double {
        let x = min(max((t - a) / (b - a), 0), 1)
        return out ? 1 - pow(1 - x, 3) : x * x * (3 - 2 * x)
    }
}

/// ジャケットが別の曲のものに変わったこと（前のジャケットと、変わった時刻）
struct ArtworkChange: Equatable {
    let from: URL?
    let at: Date
}

/// ジャケットが別の曲のものに変わったことを、描くときにその場で見つける入れ物。
/// `@State` で変わったことを覚えると、次のジャケットが前のジャケットの代わりに一瞬出てしまうので、
/// 画面の描き直しを起こさない入れ物に覚えて、新しいジャケットを描くのと同じときに前のジャケットを渡す
final class ArtworkChangeTracker {
    private var identity: String?
    private var url: URL?
    private var change: ArtworkChange?

    /// 今のジャケット（identity は同じジャケットなら同じ目印）。変わったばかりなら、その変化を返す
    func observe(identity: String, url: URL?) -> ArtworkChange? {
        if let old = self.identity, old != identity {
            change = ArtworkChange(from: self.url, at: Date())
        }
        self.identity = identity
        self.url = url
        return change
    }

    /// ガラスの動きの途中か（描き直しは起こさない）。まだ描いていない新しいジャケットも、これから動く途中とみなす。
    /// finished: 動き終えた変化の時刻（`artworkGlassTransition` の onFinished で受け取ったもの）
    func isTransitioning(identity: String, finished: Date?) -> Bool {
        if let old = self.identity, old != identity { return true }
        guard let change, finished != change.at else { return false }
        return Date().timeIntervalSince(change.at) < 4
    }

    /// 最後の変化の時刻
    var lastChange: Date? { change?.at }
}

extension View {
    /// 曲が変わったときのガラスの動き（`ArtworkGlassTransition`）で、前のジャケットから入れ替える。
    /// change: 変わったこと（nil・古いときは何もしない）。cornerRadius: ジャケットの角の丸み。
    /// onFinished: 動き終えたとき（動かさなかったときも）に、その変化の時刻を渡す
    func artworkGlassTransition(change: ArtworkChange?, side: CGFloat, cornerRadius: CGFloat,
                                onFinished: ((Date) -> Void)? = nil) -> some View {
        modifier(ArtworkGlassModifier(change: change, side: side, cornerRadius: cornerRadius, onFinished: onFinished))
    }
}

/// 動きの時計。曲が変わった直後は画面が何度か止まるので、時刻の差をそのまま足すと途中（玉の所）を飛ばしてしまう。
/// 描いたコマごとに進め、1コマで進むのは長くても 1/40 秒までにする（止まった間は、動きも止まって待つ）
private final class ArtworkGlassClock {
    private var key: Date?
    private var last: Date?
    private(set) var elapsed: Double = 0

    func advance(key: Date, now: Date) -> Double {
        if self.key != key {
            self.key = key
            last = now
            elapsed = 0
            return 0
        }
        if let last { elapsed += min(max(now.timeIntervalSince(last), 0), 1.0 / 40) }
        last = now
        return elapsed
    }
}

private struct ArtworkGlassModifier: ViewModifier {
    let change: ArtworkChange?
    let side: CGFloat
    let cornerRadius: CGFloat
    let onFinished: ((Date) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clock = ArtworkGlassClock()
    /// 動き終えた変化（描き直しを止めるため）
    @State private var finished: Date?

    /// 入れ替えの途中か（その間は、ガラスの外が前のジャケット）。
    /// 変わってから時間が経っていれば（向きを変えて描き直したときなど）何もしない
    private var isActive: Bool {
        guard let change, !reduceMotion, finished != change.at else { return false }
        return Date().timeIntervalSince(change.at) < 4
    }

    // 動いていないときも同じ形のまま（TimelineView を止めるだけ）にして、中のジャケットを作り直さない
    func body(content: Content) -> some View {
        let active = isActive
        TimelineView(.animation(minimumInterval: nil, paused: !active)) { context in
            let t = active ? clock.advance(key: change?.at ?? context.date, now: context.date) : ArtworkGlassTransition.duration
            // 終わりまで進んだら、止める合図（task）を待つ間も、もう何も重ねない（見た目は終わったときと同じ）
            let running = active && t < ArtworkGlassTransition.duration
            let frame = ArtworkGlassTransition.frame(at: t, endRoundness: endRoundness(side, cornerRadius))
            ZStack {
                // ガラスの外は前のジャケット
                if running {
                    Artwork(url: change?.from, size: side, cornerRadius: cornerRadius)
                }
                content.modifier(ArtworkGlassLayers(frame: frame, side: side, enabled: running))
            }
        }
        .task(id: change?.at) {
            guard let change else { return }
            // 時計が終わりまで進んだら止める（止まっていた分だけ、時刻より遅れて終わる）
            while !Task.isCancelled, !reduceMotion, clock.elapsed < ArtworkGlassTransition.duration,
                  Date().timeIntervalSince(change.at) < 4 {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled else { return }
            finished = change.at
            onFinished?(change.at)
        }
    }
}

/// 広がりきったときの角の丸み（ジャケットの角と同じ）
private func endRoundness(_ side: CGFloat, _ cornerRadius: CGFloat) -> CGFloat {
    side > 0 ? min(max(cornerRadius, 0) / (side / 2), 1) : 0
}

/// ある時点のガラス（次のジャケットをガラスの形で切り抜いて曲げ、上に光を重ねる）
private struct ArtworkGlassLayers: ViewModifier {
    let frame: ArtworkGlassTransition.Frame
    let side: CGFloat
    let enabled: Bool

    func body(content: Content) -> some View {
        let w = side * frame.size
        let half = w / 2
        // 縁の曲がる幅は、ジャケットの大きさで決める（広がっても太くなりすぎない）
        let rim = min(half * 0.24, side * 0.07)
        content
            // 下の絵をガラス越しに曲げる（玉・四角の中だけ）
            .layerEffect(ShaderLibrary.artworkGlassLens(.float2(side / 2, side / 2), .float(half),
                                                        .float(half * frame.roundness), .float(frame.lens),
                                                        .float(frame.bulge), .float(rim), .float2(side, side)),
                         maxSampleOffset: CGSize(width: 64, height: 64), isEnabled: enabled && frame.size > 0.001)
            // ガラスの中だけ次のジャケット（外は下の前のジャケットが見える）
            .mask {
                if enabled {
                    RoundedRectangle(cornerRadius: half * frame.roundness, style: .continuous)
                        .frame(width: w, height: w)
                        .opacity(frame.appear)
                } else {
                    Rectangle()
                }
            }
            .overlay {
                if enabled, frame.isVisible {
                    ArtworkGlassOverlay(frame: frame, width: w, side: side, bevel: rim)
                }
            }
    }
}

#if DEBUG
extension View {
    /// 決まった時点のガラスを描く（`--artwork-glass-demo` で見た目を確かめる）。previous: 前のジャケット
    func artworkGlass(at t: Double, side: CGFloat, cornerRadius: CGFloat = 0, previous: some View) -> some View {
        ZStack {
            previous
            modifier(ArtworkGlassLayers(frame: ArtworkGlassTransition.frame(at: t, endRoundness: endRoundness(side, cornerRadius)),
                                        side: side, enabled: true))
        }
    }
}
#endif

/// ガラスの上に重ねる見た目（曇りと色だまり・映り込み・まだらの虹色・面取り・縁で分かれる光・波紋）
private struct ArtworkGlassOverlay: View {
    let frame: ArtworkGlassTransition.Frame
    let width: CGFloat
    let side: CGFloat
    /// 縁から面取りの線までの幅（シェーダーで絵が曲がる幅と同じ）
    let bevel: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: width / 2 * frame.roundness, style: .continuous)
        // 縁の光の太さはジャケットの大きさで決める（広がっても太くなりすぎない）
        let line = max(min(width * 0.02, side * 0.014), 1)
        // 見えない（濃さが0の）層は描かない（ぼかしは重いので、晴れたあとの曇りなどを毎コマ描かない）
        ZStack {
            if frame.frost > 0.001 || frame.tint > 0.001 { frost(shape) }
            if frame.specular > 0.001 { specular }
            if frame.iridescence > 0.001 { iridescence(shape, line: line) }
            if frame.rim > 0.001 { bevelLines(shape) }
            if frame.dispersion > 0.001 { dispersion(shape, line: line) }
            ripple
        }
        .frame(width: width, height: width)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 白い曇り（縁ほど白い）と、その中の色だまり（右下に黄・橙、左に青、上に少し桃）
    private func frost(_ shape: RoundedRectangle) -> some View {
        ZStack {
            shape.fill(RadialGradient(colors: [.white.opacity(frame.frost * 0.78), .white.opacity(frame.frost)],
                                      center: .center, startRadius: 0, endRadius: width * 0.6))
            // 色だまり
            Group {
                Ellipse().fill(Color(red: 1, green: 0.78, blue: 0.2))
                    .frame(width: width * 0.36, height: width * 0.28)
                    .offset(x: width * 0.2, y: width * 0.26)
                Ellipse().fill(Color(red: 1, green: 0.5, blue: 0.25))
                    .frame(width: width * 0.16, height: width * 0.14)
                    .offset(x: width * 0.32, y: width * 0.12)
                Ellipse().fill(Color(red: 0.2, green: 0.45, blue: 1))
                    .frame(width: width * 0.12, height: width * 0.36)
                    .offset(x: -width * 0.38, y: -width * 0.04)
                Ellipse().fill(Color(red: 1, green: 0.4, blue: 0.7))
                    .frame(width: width * 0.14, height: width * 0.08)
                    .offset(x: -width * 0.12, y: -width * 0.36)
            }
            .opacity(frame.tint * 0.8)
        }
        .compositingGroup()
        .blur(radius: width * 0.045)
        .mask(shape)
        // 重ねた色とぼかしを、1回でまとめて描く
        .drawingGroup()
    }

    /// 玉の左上の白い映り込み（現れてすぐだけ）
    private var specular: some View {
        Ellipse()
            .fill(.white)
            .frame(width: width * 0.1, height: width * 0.19)
            .rotationEffect(.degrees(12))
            .offset(x: -width * 0.22, y: -width * 0.04)
            .blur(radius: width * 0.012)
            .opacity(frame.specular * 0.9)
    }

    /// 縁の内側に浮く、薄い膜のまだらな虹色（2重に、逆向きに流れる）
    private func iridescence(_ shape: RoundedRectangle, line: CGFloat) -> some View {
        let patches: [Gradient.Stop] = [
            .init(color: .clear, location: 0), .init(color: .pink, location: 0.06), .init(color: .clear, location: 0.14),
            .init(color: .cyan, location: 0.22), .init(color: .clear, location: 0.3), .init(color: .yellow, location: 0.4),
            .init(color: .yellow, location: 0.46), .init(color: .clear, location: 0.55), .init(color: .purple, location: 0.66),
            .init(color: .clear, location: 0.74), .init(color: .cyan, location: 0.84), .init(color: .clear, location: 0.92),
            .init(color: .clear, location: 1),
        ]
        // 2本の帯は、互いにも光を足し合う（まとめて描いても、重なった所が明るくなるように）
        return ZStack {
            shape.inset(by: line * 0.4)
                .strokeBorder(AngularGradient(stops: patches, center: .center, angle: .degrees(frame.spin)), lineWidth: line * 1.3)
                .blendMode(.plusLighter)
            shape.inset(by: line * 1.2)
                .strokeBorder(AngularGradient(stops: patches, center: .center, angle: .degrees(-frame.spin * 0.7 + 140)),
                              lineWidth: line * 0.9)
                .opacity(0.6)
                .blendMode(.plusLighter)
        }
        .blur(radius: line * 0.55)
        // 形で切り抜き、濃さも付けてから、1回でまとめて描く（加える光なので、切り抜いてから重ねても同じ）
        .mask(shape)
        .opacity(frame.iridescence)
        .drawingGroup()
        .blendMode(.plusLighter)
    }

    /// 細い縁（外）と、少し内側の面取りの線。縁のすぐ内側は、曲がりで少し暗い
    private func bevelLines(_ shape: RoundedRectangle) -> some View {
        ZStack {
            shape.inset(by: 1.2).strokeBorder(.black.opacity(0.14), lineWidth: 1.2)
            shape.strokeBorder(LinearGradient(colors: [.white, .white.opacity(0.45), .white.opacity(0.85)],
                                              startPoint: .top, endPoint: .bottom),
                               lineWidth: max(width * 0.004, 0.8))
            shape.inset(by: bevel).strokeBorder(.white.opacity(0.22), lineWidth: 0.7)
                .opacity(frame.roundness < 0.98 ? 1 : 0.4)
        }
        .opacity(frame.rim)
    }

    /// 縁で分かれる光（外側から赤・橙→黄→白→水色→青）。右上と左下の角が明るく、終わりは角へ縮む
    private func dispersion(_ shape: RoundedRectangle, line: CGFloat) -> some View {
        // 6本の線は、互いにも光を足し合う（まとめて描いても、重なった所が白く光るように）
        ZStack {
            Group {
                shape.strokeBorder(Color(red: 1, green: 0.25, blue: 0.2), lineWidth: line * 0.55)
                shape.inset(by: line * 0.45).strokeBorder(Color(red: 1, green: 0.62, blue: 0.15), lineWidth: line * 0.6)
                shape.inset(by: line * 0.9).strokeBorder(Color(red: 1, green: 0.95, blue: 0.5), lineWidth: line * 0.55)
                shape.inset(by: line * 1.3).strokeBorder(.white.opacity(0.7), lineWidth: line * 0.5)
                shape.inset(by: line * 1.7).strokeBorder(Color(red: 0.3, green: 0.85, blue: 1), lineWidth: line * 0.8)
                shape.inset(by: line * 2.4).strokeBorder(Color(red: 0.15, green: 0.3, blue: 1), lineWidth: line * 1.2)
                    .blur(radius: line * 0.6)
            }
            .blendMode(.plusLighter)
        }
        .blur(radius: line * 0.22)
        .mask(cornerLight)
        // 形で切り抜き、濃さも付けてから、6本の線とぼかしを1回でまとめて描く（加える光なので、切り抜いてから重ねても同じ）
        .mask(shape)
        .opacity(frame.dispersion)
        .drawingGroup()
        .blendMode(.plusLighter)
    }

    /// 右上と左下の角を明るくする、ぐるりと回る濃さ（角の外は cornerBase）
    private var cornerLight: some View {
        let spread = max(frame.cornerSpread, 1)
        let colors = (0...72).map { i -> Color in
            let angle = Double(i) * 5
            // SwiftUI の角度は右が0度で時計回り。右上は315度、左下は135度
            let near = [315.0, 135.0].map { peak -> Double in
                let d = abs(((angle - peak).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180)
                return max(0, 1 - d / spread)
            }.max() ?? 0
            return .white.opacity(max(frame.cornerBase, near * near * (3 - 2 * near)))
        }
        return AngularGradient(colors: colors, center: .center, angle: .degrees(frame.cornerTurn))
    }

    /// 玉の外に広がって消える波紋の輪（2つ）
    @ViewBuilder
    private var ripple: some View {
        if let p = frame.ripple {
            ForEach(0..<2, id: \.self) { i in
                let q = min(max(p - Double(i) * 0.3, 0), 1)
                Circle()
                    .stroke(.white.opacity(0.5), lineWidth: 1.2)
                    .scaleEffect(1.04 + 0.32 * q)
                    .opacity(q > 0 ? (1 - q) * 0.7 : 0)
            }
        }
    }
}

// MARK: - 歌詞の1行の登場

/// 曲が変わったときの、歌詞の1行（暗いガラスごと）の出方。
/// ジャケットのガラスが玉から広がりきるまでは隠しておき、広がりきる頃に、
/// 下からぼけた所から少し大きくなりながら浮かび上がる（わずかに行き過ぎて戻る）
enum LyricEntrance {
    /// 隠しておく間（ガラスが広がりきるまで）
    static let delay = 0.42
    /// 浮かび上がるのにかかる時間
    static let rise = 0.75

    /// t 秒の時点の進み（0: 隠れている, 1: いつもの姿。途中で少しだけ 1 を超える）
    static func progress(at t: Double) -> Double {
        let x = min(max((t - delay) / rise, 0), 1)
        // ゆっくり動き出して、終わりの手前で少し行き過ぎて戻る
        let smooth = x * x * (3 - 2 * x)
        return smooth + 0.06 * sin(.pi * x) * x
    }
}

extension View {
    /// 曲が変わったときの、歌詞の1行の登場（`LyricEntrance`）。change はジャケットのガラスと同じもの
    func lyricEntrance(change: ArtworkChange?) -> some View {
        modifier(LyricEntranceModifier(change: change))
    }
}

private struct LyricEntranceModifier: ViewModifier {
    let change: ArtworkChange?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clock = ArtworkGlassClock()
    @State private var finished: Date?

    private var isActive: Bool {
        guard let change, !reduceMotion, finished != change.at else { return false }
        return Date().timeIntervalSince(change.at) < 4
    }

    func body(content: Content) -> some View {
        let active = isActive
        TimelineView(.animation(minimumInterval: nil, paused: !active)) { context in
            let t = active ? clock.advance(key: change?.at ?? context.date, now: context.date) : .infinity
            let p = active ? LyricEntrance.progress(at: t) : 1
            let shown = min(max(p, 0), 1)
            content
                .scaleEffect(0.82 + 0.18 * p, anchor: .bottom)
                .offset(y: 18 * (1 - p))
                .blur(radius: 10 * (1 - shown))
                .opacity(shown)
        }
        .task(id: change?.at) {
            guard let change else { return }
            let end = LyricEntrance.delay + LyricEntrance.rise
            while !Task.isCancelled, clock.elapsed < end, Date().timeIntervalSince(change.at) < 4 {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled else { return }
            finished = change.at
        }
    }
}
