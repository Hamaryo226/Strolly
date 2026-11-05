import SwiftUI

/// アプリのアイコンの「点くん」（ヘッドホンをした白い丸）を、正面から描く。
/// 形と比率は 3D で組んだ試作（`design/character-3d/Tenkun3D.swift`）に合わせる:
/// バンドは頭から少し浮かせて真上を通し、耳あては目の高さの真横に付けて、桃色のクッションを頭に当てる。
///
/// 負荷を軽くするため、2枚に分けて描く:
/// - 体（頭・ヘッドホン・ほっぺ）: 色の切り替え以外では描き直さない
/// - 目と口: まばたき・表情・口の動きのときだけ描き直す。見ている向き（`gaze`）は描き直さずに位置をずらすだけ
struct TenkunFace: View {
    enum Mood: Equatable {
        /// にっこり（ふだん）
        case smile
        /// 口を開けて話している
        case talking
        /// 目を閉じて眠そう（記録を休んでいる・話せないとき）
        case sleepy
        /// 考え中（目を上に寄せる）
        case thinking
    }

    var mood: Mood = .smile
    /// まばたきをするか（小さく並べるときや、動きを減らす設定では止める）
    var blinks = true
    /// 見ている向き（-1〜1。0 なら正面）。目と口を少しずらす（アニメーションで動かせる）
    var gaze: CGPoint = .zero

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blinking = false
    @State private var mouthOpen = false

    var body: some View {
        GeometryReader { proxy in
            let s = min(proxy.size.width, proxy.size.height)
            let r = Self.headRadius(for: s)
            ZStack {
                TenkunBody(palette: palette)
                TenkunFeatures(palette: palette, mood: mood, closed: blinking || mood == .sleepy, mouthOpen: mouthOpen)
                    .offset(x: gaze.x * r * 0.05, y: gaze.y * r * 0.035)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
        .task(id: blinks && !reduceMotion) {
            guard blinks && !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double.random(in: 2.5...5)))
                blinking = true
                try? await Task.sleep(for: .milliseconds(120))
                blinking = false
            }
        }
        .task(id: mood == .talking && !reduceMotion) {
            guard mood == .talking, !reduceMotion else { mouthOpen = false; return }
            while !Task.isCancelled {
                mouthOpen.toggle()
                try? await Task.sleep(for: .milliseconds(160))
            }
            mouthOpen = false
        }
    }

    /// 枠の大きさから頭の半径を決める（横は耳あてまで 2.8 倍、縦はバンドの上まで 2.25 倍あるので、少し余裕を持たせる）
    static func headRadius(for side: CGFloat) -> CGFloat { side / 2.9 }
    /// 頭の中心（バンドの分だけ、枠の中心より少し下）
    static func headCenter(in size: CGSize) -> CGPoint {
        let r = headRadius(for: min(size.width, size.height))
        return CGPoint(x: size.width / 2, y: size.height / 2 + r * 0.11)
    }

    struct Palette: Equatable {
        var face: Color, faceShade: Color, band: Color, bandShade: Color, bandLight: Color, cushion: Color, ink: Color, cheek: Color
    }

    private var palette: Palette {
        if colorScheme == .dark {
            Palette(face: Color(hex: 0xF2F5FF), faceShade: Color(hex: 0xC9D6F5), band: Color(hex: 0xFF5C86),
                    bandShade: Color(hex: 0xC92E5C), bandLight: Color(hex: 0xFF8AA8), cushion: Color(hex: 0xFFC2D3),
                    ink: Color(hex: 0x0B1E5B), cheek: Color(hex: 0xFF7A9C).opacity(0.45))
        } else {
            Palette(face: .white, faceShade: Color(hex: 0xE3EEFF), band: Color(hex: 0xF23D6E),
                    bandShade: Color(hex: 0xC21F50), bandLight: Color(hex: 0xF7779A), cushion: Color(hex: 0xFFB3C7),
                    ink: Color(hex: 0x0B1E5B), cheek: Color(hex: 0xFF7A9C).opacity(0.5))
        }
    }
}

/// 点くんの体（頭・ヘッドホン・ほっぺ）。色が変わらなければ描き直さない
private struct TenkunBody: View, Equatable {
    let palette: TenkunFace.Palette

    var body: some View {
        Canvas { context, size in
            let c = palette
            let r = TenkunFace.headRadius(for: min(size.width, size.height))
            let o = TenkunFace.headCenter(in: size)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + x * r, y: o.y + y * r) }
            func rect(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> CGRect {
                CGRect(x: o.x + x0 * r, y: o.y + y0 * r, width: (x1 - x0) * r, height: (y1 - y0) * r)
            }
            func arc(_ radius: CGFloat, _ from: Double, _ to: Double) -> Path {
                Path { $0.addArc(center: o, radius: radius * r, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false) }
            }

            // バンド（頭から少し浮かせて真上を通る。両端は耳あての上の裏に隠れる）
            context.stroke(arc(1.145, 192, 348), with: .color(c.band), style: StrokeStyle(lineWidth: 0.15 * r, lineCap: .round))
            // 内側の当て布（頭に近い側の細い濃い帯）
            context.stroke(arc(1.065, 206, 334), with: .color(c.bandShade), style: StrokeStyle(lineWidth: 0.045 * r, lineCap: .round))
            // バンドの照り
            context.stroke(arc(1.17, 222, 262), with: .color(.white.opacity(0.4)), style: StrokeStyle(lineWidth: 0.035 * r, lineCap: .round))

            // 頭（上から下へ少し青く。左上に照り）
            let head = Path(ellipseIn: rect(-1, -1, 1, 1))
            var shadowed = context
            shadowed.addFilter(.shadow(color: .black.opacity(0.14), radius: 0.08 * r, y: 0.05 * r))
            shadowed.fill(head, with: .color(c.face))
            context.fill(head, with: .linearGradient(Gradient(colors: [c.face, c.faceShade]), startPoint: p(0, -0.2), endPoint: p(0, 1)))
            context.drawLayer { layer in
                layer.clip(to: head)
                let glow = p(-0.36, -0.6)
                layer.fill(Path(ellipseIn: CGRect(x: glow.x - 0.8 * r, y: glow.y - 0.8 * r, width: 1.6 * r, height: 1.6 * r)),
                           with: .radialGradient(Gradient(colors: [.white.opacity(0.95), .white.opacity(0)]),
                                                 center: glow, startRadius: 0, endRadius: 0.8 * r))
            }

            // ほっぺ
            for side in [-1.0, 1.0] {
                context.fill(Path(ellipseIn: rect(side * 0.47 - 0.13, 0.1, side * 0.47 + 0.13, 0.25)), with: .color(c.cheek))
            }

            // 耳あて（目の高さの真横。頭に当たるクッション → 殻 → 外側のふた の順に重ねる）
            for side in [-1.0, 1.0] {
                func xs(_ a: CGFloat, _ b: CGFloat) -> (CGFloat, CGFloat) { side < 0 ? (-b, -a) : (a, b) }
                let (c0, c1) = xs(0.9, 1.1)
                context.fill(Path(roundedRect: rect(c0, -0.36, c1, 0.36), cornerRadius: 0.1 * r), with: .color(c.cushion))
                let (s0, s1) = xs(1.04, 1.36)
                let shell = Path(roundedRect: rect(s0, -0.42, s1, 0.42), cornerRadius: 0.13 * r)
                var shellShadow = context
                shellShadow.addFilter(.shadow(color: .black.opacity(0.12), radius: 0.05 * r, y: 0.03 * r))
                shellShadow.fill(shell, with: .color(c.band))
                // ふたの縁（外側の、少し明るいふくらみ）
                let (f0, f1) = xs(1.27, 1.36)
                context.fill(Path(roundedRect: rect(f0, -0.38, f1, 0.38), cornerRadius: 0.045 * r), with: .color(c.bandLight))
                // 殻の照り
                let (h0, h1) = xs(1.1, 1.17)
                context.fill(Path(roundedRect: rect(h0, -0.3, h1, 0.12), cornerRadius: 0.035 * r), with: .color(.white.opacity(0.32)))
            }
        }
    }
}

/// 点くんの目と口（まばたき・表情・口の動きのときだけ描き直す）
private struct TenkunFeatures: View, Equatable {
    let palette: TenkunFace.Palette
    let mood: TenkunFace.Mood
    let closed: Bool
    let mouthOpen: Bool

    var body: some View {
        Canvas { context, size in
            let c = palette
            let r = TenkunFace.headRadius(for: min(size.width, size.height))
            let o = TenkunFace.headCenter(in: size)
            let ink = GraphicsContext.Shading.color(c.ink)

            // 目（考え中は上の方を見る）
            let lift: CGFloat = mood == .thinking ? -0.06 : 0
            let shift: CGFloat = mood == .thinking ? 0.04 : 0
            for side in [-1.0, 1.0] {
                let ex = o.x + (side * 0.25 + shift) * r
                let ey = o.y + (-0.03 + lift) * r
                if closed {
                    var lid = Path()
                    lid.move(to: CGPoint(x: ex - 0.075 * r, y: ey))
                    lid.addQuadCurve(to: CGPoint(x: ex + 0.075 * r, y: ey), control: CGPoint(x: ex, y: ey + 0.065 * r))
                    context.stroke(lid, with: ink, style: StrokeStyle(lineWidth: 0.045 * r, lineCap: .round))
                } else {
                    context.fill(Path(ellipseIn: CGRect(x: ex - 0.067 * r, y: ey - 0.1 * r, width: 0.134 * r, height: 0.2 * r)), with: ink)
                    // 目の照り
                    context.fill(Path(ellipseIn: CGRect(x: ex + 0.0 * r, y: ey - 0.075 * r, width: 0.045 * r, height: 0.045 * r)),
                                 with: .color(.white))
                }
            }

            // 口
            let my = o.y + 0.06 * r
            switch mood {
            case .talking where mouthOpen:
                context.fill(Path(ellipseIn: CGRect(x: o.x - 0.08 * r, y: my - 0.02 * r, width: 0.16 * r, height: 0.13 * r)), with: ink)
            case .thinking:
                var mouth = Path()
                mouth.move(to: CGPoint(x: o.x - 0.05 * r, y: my + 0.05 * r))
                mouth.addLine(to: CGPoint(x: o.x + 0.07 * r, y: my + 0.03 * r))
                context.stroke(mouth, with: ink, style: StrokeStyle(lineWidth: 0.045 * r, lineCap: .round))
            case .sleepy:
                context.fill(Path(ellipseIn: CGRect(x: o.x - 0.04 * r, y: my + 0.01 * r, width: 0.08 * r, height: 0.07 * r)), with: ink)
            default:
                var mouth = Path()
                mouth.addArc(center: CGPoint(x: o.x, y: my - 0.02 * r), radius: 0.11 * r,
                             startAngle: .degrees(32), endAngle: .degrees(148), clockwise: false)
                context.stroke(mouth, with: ink, style: StrokeStyle(lineWidth: 0.045 * r, lineCap: .round))
            }
        }
    }
}

/// 生きているように動く点くん（チャットの上に浮かべる）。丸い窓の中で、息をする・ふわふわ揺れる・首をかしげる・きょろきょろする。
/// 考え中は首をかしげて上を見て、話している間は弾むように揺れる。押すと跳ねる。動きを減らす設定では止まる。
///
/// 負荷を軽くするため、毎フレーム描き直さない。揺れ・傾き・息は、繰り返しのアニメーション（画面の移動・拡大縮小だけで、
/// 絵は描き直さない）で動かし、見る向きは数秒に1回だけ変える
struct TenkunAvatar: View {
    var mood: TenkunFace.Mood = .smile
    var size: CGFloat = 92
    var name: String = "点くん"

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hops = 0
    /// 繰り返しの動き（true と false の間を、それぞれの速さで行き来する）
    @State private var breathe = false
    @State private var bob = false
    @State private var sway = false
    @State private var bounce = false
    @State private var gaze: CGPoint = .zero

    var body: some View {
        VStack(spacing: -size * 0.14) {
            TenkunFace(mood: mood, gaze: gaze)
                .frame(width: size * 0.9, height: size * 0.9)
                // 息（少しふくらんで、縦に縮む）
                .scaleEffect(x: breathe ? 1.012 : 0.992, y: breathe ? 0.982 : 1.012, anchor: .bottom)
                // 話している間の弾み
                .offset(y: bounce ? -size * 0.03 : 0)
                // 首のかしげ（考え中は大きく）
                .rotationEffect(.degrees(tilt), anchor: .bottom)
                // ふわふわ上下
                .offset(y: (bob ? -1 : 1) * size * 0.022 + size * 0.07)
                .keyframeAnimator(initialValue: Hop(), trigger: hops) { face, hop in
                    face.scaleEffect(x: hop.squash, y: 2 - hop.squash, anchor: .bottom).offset(y: hop.lift)
                } keyframes: { _ in
                    KeyframeTrack(\.lift) {
                        SpringKeyframe(-size * 0.12, duration: 0.18)
                        SpringKeyframe(0, duration: 0.45, spring: .bouncy(extraBounce: 0.2))
                    }
                    KeyframeTrack(\.squash) {
                        CubicKeyframe(1.08, duration: 0.08)
                        CubicKeyframe(0.94, duration: 0.15)
                        SpringKeyframe(1, duration: 0.4, spring: .bouncy)
                    }
                }
                .frame(width: size, height: size)
                .background { window }
                .clipShape(Circle())
                .overlay { Circle().strokeBorder(.white.opacity(colorScheme == .dark ? 0.12 : 0.6), lineWidth: 1) }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.15), radius: 12, y: 6)
                .contentShape(Circle())
                .onTapGesture { hops += 1 }
                .sensoryFeedback(.impact(weight: .light), trigger: hops)

            Text(name)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .glassCard(cornerRadius: 18)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .onAppear(perform: startIdle)
        .onChange(of: mood) { updateBounce() }
        // 見る向き。ふだんは数秒に1回だけ変え（その間は描き直さない）、考え中・話し中は決まった向き
        .task(id: mood) {
            guard !reduceMotion else { return }
            switch mood {
            case .thinking: withAnimation(.easeInOut(duration: 0.4)) { gaze = CGPoint(x: 0.7, y: -0.9) }
            case .talking: withAnimation(.easeInOut(duration: 0.3)) { gaze = CGPoint(x: 0, y: 0.3) }
            case .sleepy: withAnimation(.easeInOut(duration: 0.4)) { gaze = .zero }
            case .smile:
                while !Task.isCancelled {
                    let next = Double.random(in: 0...1) < 0.4 ? CGPoint.zero
                        : CGPoint(x: .random(in: -1...1), y: .random(in: -0.8...0.5))
                    withAnimation(.easeInOut(duration: 0.45)) { gaze = next }
                    try? await Task.sleep(for: .seconds(.random(in: 2.4...4.2)))
                }
            }
        }
    }

    private var tilt: Double {
        switch mood {
        case .thinking: 9 + (sway ? 2 : -2)
        case .sleepy: -6 + (sway ? 2 : -2)
        default: sway ? 3 : -3
        }
    }

    /// ふだんの動きを始める（それぞれの速さをずらして、同じ動きの繰り返しに見えないようにする）
    private func startIdle() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { breathe = true }
        withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: true)) { bob = true }
        withAnimation(.easeInOut(duration: 2.7).repeatForever(autoreverses: true)) { sway = true }
        updateBounce()
    }

    private func updateBounce() {
        guard !reduceMotion else { return }
        if mood == .talking {
            withAnimation(.easeInOut(duration: 0.16).repeatForever(autoreverses: true)) { bounce = true }
        } else {
            withAnimation(.easeOut(duration: 0.2)) { bounce = false }
        }
    }

    /// 丸い窓の中の背景（アイコンと同じ、やわらかい色のにじみ）
    private var window: some View {
        let dark = colorScheme == .dark
        return ZStack {
            LinearGradient(colors: dark ? [Color(hex: 0x0E1838), Color(hex: 0x060A1C)] : [Color(hex: 0xE8F2FF), Color(hex: 0xCFE4FF)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color(hex: dark ? 0x2E5BD6 : 0x4F9FFD).opacity(dark ? 0.7 : 0.8), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: size * 0.7)
            RadialGradient(colors: [Color(hex: dark ? 0x14B8A6 : 0x79E0D4).opacity(0.6), .clear],
                           center: .bottomLeading, startRadius: 0, endRadius: size * 0.6)
            RadialGradient(colors: [Color(hex: dark ? 0x6B5BD6 : 0xFFF2DF).opacity(dark ? 0.4 : 0.9), .clear],
                           center: .topLeading, startRadius: 0, endRadius: size * 0.5)
        }
        .drawingGroup()
    }

    private struct Hop {
        var lift: CGFloat = 0
        var squash: CGFloat = 1
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

#Preview {
    VStack(spacing: 24) {
        HStack {
            TenkunFace(mood: .smile).frame(width: 100)
            TenkunFace(mood: .talking).frame(width: 100)
            TenkunFace(mood: .sleepy).frame(width: 100)
            TenkunFace(mood: .thinking).frame(width: 100)
        }
        TenkunAvatar()
    }
    .padding()
}
