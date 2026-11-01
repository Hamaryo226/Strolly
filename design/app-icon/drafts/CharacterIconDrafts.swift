import AppKit
import CoreGraphics

// アプリのアイコンの候補（キャラクター版）。docs/app-icon-design.md
// 使い方: swift design/app-icon/drafts/CharacterIconDrafts.swift <note|pin|vinyl|sneaker|headphones|dot-sunset|snail|cassette|earbuds|footnotes|waveroad|sticker> <書き出し先.png>
let name = CommandLine.arguments[1]
let out = CommandLine.arguments[2]
let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)

func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}
func white(_ a: CGFloat = 1) -> CGColor { CGColor(gray: 1, alpha: a) }
func linear(_ c: [CGColor], _ l: [CGFloat]? = nil, _ a: CGPoint, _ b: CGPoint) {
    let locs = l ?? (0..<c.count).map { CGFloat($0) / CGFloat(max(c.count - 1, 1)) }
    ctx.drawLinearGradient(CGGradient(colorsSpace: cs, colors: c as CFArray, locations: locs)!, start: a, end: b,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func radial(_ c: [CGColor], _ p: CGPoint, _ r: CGFloat) {
    ctx.drawRadialGradient(CGGradient(colorsSpace: cs, colors: c as CFArray, locations: [0, 1])!,
                           startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
}
func fillBG(_ c: [CGColor]) { linear(c, nil, .zero, CGPoint(x: S, y: S)) }
func shadow(_ blur: CGFloat = 60, _ c: CGColor = rgb(0x001A66, 0.4), dx: CGFloat = -10, dy: CGFloat = -18, _ body: () -> Void) {
    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: dx, height: dy), blur: blur, color: c); body(); ctx.restoreGState()
}
func stroke(_ p: CGPath, _ w: CGFloat, _ c: CGColor) {
    ctx.saveGState(); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.addPath(p); ctx.setLineWidth(w); ctx.setStrokeColor(c); ctx.strokePath(); ctx.restoreGState()
}
func gradientStroke(_ p: CGPath, _ w: CGFloat, _ c: [CGColor], _ a: CGPoint, _ b: CGPoint) {
    ctx.saveGState(); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.addPath(p); ctx.setLineWidth(w); ctx.replacePathWithStrokedPath(); ctx.clip()
    linear(c, nil, a, b); ctx.restoreGState()
}
func fill(_ p: CGPath, _ c: CGColor) { ctx.addPath(p); ctx.setFillColor(c); ctx.fillPath() }
func ellipse(_ r: CGRect) -> CGPath { CGPath(ellipseIn: r, transform: nil) }
func circle(_ c: CGPoint, _ r: CGFloat) -> CGPath { ellipse(CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)) }

/// 目・口・ほっぺ（中心 origin、scale 倍）
func face(at o: CGPoint, scale k: CGFloat = 1, ink: CGColor = rgb(0x0B1E5B), cheek: CGColor? = rgb(0xFF7A9C, 0.45), wink: Bool = false) {
    ctx.saveGState(); ctx.translateBy(x: o.x, y: o.y); ctx.scaleBy(x: k, y: k)
    ctx.setFillColor(ink)
    ctx.fillEllipse(in: CGRect(x: -106, y: -39, width: 52, height: 78))
    if wink {
        let p = CGMutablePath(); p.move(to: CGPoint(x: 52, y: 6)); p.addQuadCurve(to: CGPoint(x: 112, y: 6), control: CGPoint(x: 82, y: -30))
        stroke(p, 20, ink)
    } else {
        ctx.fillEllipse(in: CGRect(x: 54, y: -39, width: 52, height: 78))
    }
    if let cheek {
        ctx.setFillColor(cheek)
        ctx.fillEllipse(in: CGRect(x: -168, y: 34, width: 74, height: 44))
        ctx.fillEllipse(in: CGRect(x: 94, y: 34, width: 74, height: 44))
    }
    let m = CGMutablePath(); m.addArc(center: CGPoint(x: 0, y: 50), radius: 46, startAngle: .pi * 0.18, endAngle: .pi * 0.82, clockwise: false)
    stroke(m, 22, ink)
    ctx.restoreGState()
}

func mapRoadsColor(_ c: CGColor) {
    ctx.saveGState(); ctx.setStrokeColor(c); ctx.setLineCap(.round); ctx.setLineWidth(30)
    for (p, q) in [(CGPoint(x: 230, y: -40), CGPoint(x: 470, y: 1080)), (CGPoint(x: -40, y: 250), CGPoint(x: 1080, y: 60)),
                   (CGPoint(x: -40, y: 610), CGPoint(x: 1080, y: 420)), (CGPoint(x: 640, y: -40), CGPoint(x: 900, y: 1080))] {
        ctx.move(to: p); ctx.addLine(to: q)
    }
    ctx.strokePath(); ctx.restoreGState()
}

func mapRoads(_ a: CGFloat) {
    ctx.saveGState(); ctx.setStrokeColor(white(a)); ctx.setLineCap(.round); ctx.setLineWidth(30)
    for (p, q) in [(CGPoint(x: 230, y: -40), CGPoint(x: 470, y: 1080)), (CGPoint(x: -40, y: 250), CGPoint(x: 1080, y: 60)),
                   (CGPoint(x: -40, y: 610), CGPoint(x: 1080, y: 420)), (CGPoint(x: 640, y: -40), CGPoint(x: 900, y: 1080))] {
        ctx.move(to: p); ctx.addLine(to: q)
    }
    ctx.strokePath(); ctx.restoreGState()
}

// MARK: - 3つの主役（点くん・スニーカーくん・カタツムリくん）を、色と構図を変えて描く

struct Palette {
    var bg: [CGColor]
    var glow: CGColor? = nil
    var roads: CGColor? = nil
    var route: [CGColor]
    var accent: CGColor          // ヘッドホン・ソール・殻のラベルなど
    var ink: CGColor             // 目と口
    var cheek: CGColor
    var shadow: CGColor
    var body: CGColor = white()
}

func background(_ p: Palette) {
    fillBG(p.bg)
    if let g = p.glow { radial([g, g.copy(alpha: 0)!], CGPoint(x: 140, y: 110), 600) }
    if let r = p.roads { mapRoadsColor(r) }
}

/// 歩いた道（白いふちに色のグラデーション）と、歩き始めの点
func walkedRoute(_ path: CGPath, from start: CGPoint, to end: CGPoint, _ p: Palette, width: CGFloat = 58, dashed: Bool = false) {
    if dashed {
        ctx.saveGState(); ctx.setLineDash(phase: 0, lengths: [2, width * 1.3]); stroke(path, width * 0.8, white(0.9)); ctx.restoreGState()
    } else {
        stroke(path, width + 38, white())
        gradientStroke(path, width, p.route, start, end)
    }
    fill(circle(start, width * 0.95 + 10), white()); fill(circle(start, width * 0.62), p.route[0])
}

/// 点くん（今いる所の点に顔とヘッドホン）。center に置き、angle だけ傾け、scale 倍
func drawDot(_ p: Palette, center: CGPoint, angle: CGFloat, scale k: CGFloat = 1, headphones: Bool = true, wink: Bool = false, bothCups: Bool = false) {
    ctx.saveGState(); ctx.translateBy(x: center.x, y: center.y); ctx.rotate(by: angle); ctx.scaleBy(x: k, y: k)
    let R: CGFloat = 330
    shadow(60, p.shadow) { fill(circle(.zero, R), p.body) }
    ctx.saveGState(); ctx.addPath(circle(.zero, R)); ctx.clip()
    radial([white(0.9), white(0)], CGPoint(x: -120, y: -200), 260); ctx.restoreGState()
    if headphones {
        let band = CGMutablePath(); band.addArc(center: .zero, radius: R + 58, startAngle: .pi * 1.12, endAngle: .pi * (bothCups ? 1.88 : 1.97), clockwise: false)
        stroke(band, 46, p.accent)
        // 耳あて（左右対称に置けるよう、左の位置を x で反転して右にも使う）
        for side in (bothCups ? [1, -1] : [1]) as [CGFloat] {
            ctx.saveGState(); ctx.scaleBy(x: side, y: 1)
            shadow(20, p.shadow, dx: 0, dy: 8) {
                fill(CGPath(roundedRect: CGRect(x: -414, y: -232, width: 124, height: 204), cornerWidth: 54, cornerHeight: 54, transform: nil), p.accent)
            }
            fill(CGPath(roundedRect: CGRect(x: -388, y: -198, width: 72, height: 136), cornerWidth: 30, cornerHeight: 30, transform: nil), white(0.35))
            ctx.restoreGState()
        }
    }
    // 両方の耳あてが見えるときは、顔を真ん中に（片方だけのときは、見えている側から少し離す）
    face(at: bothCups ? CGPoint(x: 0, y: -10) : CGPoint(x: -40, y: -60), ink: p.ink, cheek: p.cheek, wink: wink)
    ctx.restoreGState()
}

/// スニーカーくん（つま先が右）。heel を左下の外に出して、つま先と顔をのぞかせる
func drawSneaker(_ p: Palette, at o: CGPoint, angle: CGFloat, scale k: CGFloat = 1.15, laces: CGColor, headphones: Bool = false) {
    ctx.saveGState(); ctx.translateBy(x: o.x, y: o.y); ctx.rotate(by: angle); ctx.scaleBy(x: k, y: k)
    let shoe = CGMutablePath()
    shoe.move(to: CGPoint(x: -460, y: 200))
    shoe.addLine(to: CGPoint(x: -460, y: -230))
    shoe.addCurve(to: CGPoint(x: -120, y: -300), control1: CGPoint(x: -400, y: -330), control2: CGPoint(x: -200, y: -320))
    shoe.addCurve(to: CGPoint(x: 120, y: -80), control1: CGPoint(x: -20, y: -280), control2: CGPoint(x: 20, y: -110))
    shoe.addCurve(to: CGPoint(x: 460, y: 60), control1: CGPoint(x: 300, y: -40), control2: CGPoint(x: 460, y: -40))
    shoe.addLine(to: CGPoint(x: 460, y: 200)); shoe.closeSubpath()
    shadow(70, p.shadow) { fill(shoe, p.body) }
    ctx.saveGState(); ctx.addPath(shoe); ctx.clip(); radial([white(0.8), white(0)], CGPoint(x: -200, y: -250), 300); ctx.restoreGState()
    // つま先の補強とソール
    fill(CGPath(roundedRect: CGRect(x: -480, y: 110, width: 960, height: 120), cornerWidth: 60, cornerHeight: 60, transform: nil), p.accent)
    for i in 0..<3 {
        let y = CGFloat(-210 + i * 50)
        let l = CGMutablePath(); l.move(to: CGPoint(x: -90 + CGFloat(i) * 40, y: y)); l.addLine(to: CGPoint(x: 10 + CGFloat(i) * 40, y: y + 34)); stroke(l, 18, laces)
    }
    if headphones {
        // 靴の口にかけたヘッドホン
        let band = CGMutablePath(); band.addArc(center: CGPoint(x: -260, y: -260), radius: 170, startAngle: .pi * 1.0, endAngle: .pi * 2.0, clockwise: false)
        stroke(band, 36, laces)
        fill(CGPath(roundedRect: CGRect(x: -480, y: -300, width: 90, height: 150), cornerWidth: 40, cornerHeight: 40, transform: nil), laces)
        fill(CGPath(roundedRect: CGRect(x: -130, y: -300, width: 90, height: 150), cornerWidth: 40, cornerHeight: 40, transform: nil), laces)
    }
    face(at: CGPoint(x: 230, y: -10), scale: 0.95, ink: p.ink, cheek: p.cheek)
    ctx.restoreGState()
}

/// 音符（8分音符）
func note(at c: CGPoint, scale s: CGFloat, angle: CGFloat, _ color: CGColor) {
    ctx.saveGState(); ctx.translateBy(x: c.x, y: c.y); ctx.rotate(by: angle); ctx.scaleBy(x: s, y: s)
    fill(ellipse(CGRect(x: -70, y: 40, width: 110, height: 86)), color)
    fill(CGPath(roundedRect: CGRect(x: 18, y: -150, width: 26, height: 240), cornerWidth: 13, cornerHeight: 13, transform: nil), color)
    let f = CGMutablePath(); f.move(to: CGPoint(x: 30, y: -150)); f.addCurve(to: CGPoint(x: 120, y: -40), control1: CGPoint(x: 110, y: -130), control2: CGPoint(x: 140, y: -90))
    stroke(f, 24, color); ctx.restoreGState()
}

/// カタツムリくん（殻がレコード）。o に置き、scale 倍
func drawSnail(_ p: Palette, at o: CGPoint, angle: CGFloat = -0.08, scale k: CGFloat = 0.82, shell: CGColor = rgb(0x1A1A22), headphones: Bool = false) {
    ctx.saveGState(); ctx.translateBy(x: o.x, y: o.y); ctx.rotate(by: angle); ctx.scaleBy(x: k, y: k)
    let body = CGMutablePath()
    body.move(to: CGPoint(x: -360, y: 230)); body.addLine(to: CGPoint(x: 420, y: 230))
    body.addCurve(to: CGPoint(x: 440, y: -150), control1: CGPoint(x: 520, y: 230), control2: CGPoint(x: 520, y: -150))
    body.addCurve(to: CGPoint(x: 240, y: 90), control1: CGPoint(x: 340, y: -150), control2: CGPoint(x: 300, y: 60))
    body.addLine(to: CGPoint(x: -360, y: 120)); body.closeSubpath()
    shadow(60, p.shadow) { fill(body, p.body) }
    for (x, dx) in [(380 as CGFloat, -40 as CGFloat), (470, 30)] {
        let a = CGMutablePath(); a.move(to: CGPoint(x: x, y: -120)); a.addLine(to: CGPoint(x: x + dx, y: -280)); stroke(a, 20, p.body)
        fill(circle(CGPoint(x: x + dx, y: -290), 26), p.body)
    }
    if headphones {
        let band = CGMutablePath(); band.addArc(center: CGPoint(x: 440, y: 0), radius: 130, startAngle: .pi * 1.05, endAngle: .pi * 1.95, clockwise: false)
        stroke(band, 26, p.accent)
        fill(CGPath(roundedRect: CGRect(x: 280, y: -40, width: 60, height: 100), cornerWidth: 28, cornerHeight: 28, transform: nil), p.accent)
    }
    face(at: CGPoint(x: 450, y: 30), scale: 0.66, ink: p.ink, cheek: p.cheek)
    let c = CGPoint(x: -20, y: -60)
    shadow(60, p.shadow) { fill(circle(c, 300), shell) }
    ctx.saveGState(); ctx.setStrokeColor(white(0.1)); ctx.setLineWidth(6)
    for r in stride(from: 280 as CGFloat, through: 140, by: -26) { ctx.addPath(circle(c, r)); ctx.strokePath() }
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(circle(c, 300)); ctx.clip()
    let sheen = CGMutablePath(); sheen.move(to: c); sheen.addArc(center: c, radius: 300, startAngle: -2.6, endAngle: -2.2, clockwise: false); sheen.closeSubpath()
    fill(sheen, white(0.12)); ctx.restoreGState()
    fill(circle(c, 110), p.accent); fill(circle(c, 22), shell)
    ctx.restoreGState()
}

/// カタツムリの光る跡（太いうすい帯と、細い白い線）
func snailTrail(_ path: CGPath, _ c: CGColor = white()) {
    stroke(path, 120, c.copy(alpha: 0.3)!); stroke(path, 50, c.copy(alpha: 0.85)!)
}

/// 点くんの基本の色（青い背景に合わせた、ピンクのヘッドホン）
func blueDot() -> Palette {
    Palette(bg: [], route: [], accent: rgb(0xF23D6E), ink: rgb(0x0B1E5B), cheek: rgb(0xFF7A9C, 0.45), shadow: rgb(0x001A66, 0.45))
}

func dotRoute() -> CGMutablePath {
    let r = CGMutablePath(); r.move(to: CGPoint(x: 150, y: 175))
    r.addCurve(to: CGPoint(x: 370, y: 460), control1: CGPoint(x: 330, y: 200), control2: CGPoint(x: 230, y: 400))
    r.addCurve(to: CGPoint(x: 640, y: 700), control1: CGPoint(x: 500, y: 515), control2: CGPoint(x: 560, y: 560))
    return r
}

switch name {

// A. 音符くん：大きな8分音符に顔。左下から傾いてのぞく。背景は夕方のオレンジ〜ピンク、歩いた道の点線
case "note":
    fillBG([rgb(0xFFB36B), rgb(0xFF6A88), rgb(0xD6407A)])
    radial([white(0.35), white(0)], CGPoint(x: 900, y: 80), 520)
    // 点線の道
    let path = CGMutablePath(); path.move(to: CGPoint(x: 960, y: 120)); path.addCurve(to: CGPoint(x: 560, y: 420), control1: CGPoint(x: 760, y: 140), control2: CGPoint(x: 760, y: 420))
    ctx.saveGState(); ctx.setLineDash(phase: 0, lengths: [2, 62]); stroke(path, 40, white(0.85)); ctx.restoreGState()
    ctx.saveGState(); ctx.translateBy(x: 330, y: 760); ctx.rotate(by: 0.22)
    // 旗と棒
    let flag = CGMutablePath(); flag.move(to: CGPoint(x: 150, y: -560)); flag.addCurve(to: CGPoint(x: 360, y: -300), control1: CGPoint(x: 300, y: -520), control2: CGPoint(x: 400, y: -420))
    flag.addCurve(to: CGPoint(x: 150, y: -420), control1: CGPoint(x: 330, y: -380), control2: CGPoint(x: 240, y: -440))
    flag.closeSubpath()
    shadow { fill(flag, white()) }
    let stem = CGPath(roundedRect: CGRect(x: 100, y: -580, width: 100, height: 560), cornerWidth: 50, cornerHeight: 50, transform: nil)
    shadow { fill(stem, white()) }
    // 玉（顔）
    let head = ellipse(CGRect(x: -320, y: -230, width: 520, height: 430))
    shadow(70) { fill(head, white()) }
    face(at: CGPoint(x: -60, y: -30), scale: 0.95, ink: rgb(0x5B1236), cheek: rgb(0xFF6A88, 0.5))
    ctx.restoreGState()

// B. 地図のピンくん：ピンに顔とイヤホン。右下からのぞく。緑の公園の地図
case "pin":
    fillBG([rgb(0xC9F27A), rgb(0x5CCB72), rgb(0x1E9E6A)])
    mapRoads(0.28)
    let route = CGMutablePath(); route.move(to: CGPoint(x: 110, y: 300)); route.addCurve(to: CGPoint(x: 520, y: 520), control1: CGPoint(x: 330, y: 240), control2: CGPoint(x: 330, y: 560))
    stroke(route, 70, white()); stroke(route, 34, rgb(0x0E7C55))
    fill(circle(CGPoint(x: 110, y: 300), 56), white()); fill(circle(CGPoint(x: 110, y: 300), 28), rgb(0x0E7C55))
    ctx.saveGState(); ctx.translateBy(x: 700, y: 610); ctx.rotate(by: -0.22); ctx.scaleBy(x: 0.8, y: 0.8)
    let pin = CGMutablePath()
    pin.addArc(center: CGPoint(x: 0, y: -60), radius: 330, startAngle: .pi * 0.78, endAngle: .pi * 0.22, clockwise: false)
    pin.addLine(to: CGPoint(x: 0, y: 520)); pin.closeSubpath()
    shadow(70, rgb(0x064D33, 0.5)) { fill(pin, rgb(0xFF5A5F)) }
    ctx.saveGState(); ctx.addPath(pin); ctx.clip()
    radial([white(0.45), white(0)], CGPoint(x: -150, y: -260), 300); ctx.restoreGState()
    fill(circle(CGPoint(x: 0, y: -70), 220), white())
    face(at: CGPoint(x: 0, y: -70), scale: 0.95, ink: rgb(0x5A1418), cheek: rgb(0xFF5A5F, 0.4))
    // イヤホンのコード
    let cord = CGMutablePath(); cord.move(to: CGPoint(x: -300, y: -60)); cord.addCurve(to: CGPoint(x: -150, y: 400), control1: CGPoint(x: -380, y: 160), control2: CGPoint(x: -250, y: 300))
    stroke(cord, 18, white())
    fill(CGPath(roundedRect: CGRect(x: -350, y: -120, width: 90, height: 120), cornerWidth: 40, cornerHeight: 40, transform: nil), white())
    ctx.restoreGState()

// C. レコードくん：レコード盤が顔。溝が道になる。右下からのぞく。黒と黄
case "vinyl":
    fillBG([rgb(0xFFE14D), rgb(0xFFC21A)])
    // 背景の道（レコードから伸びる）
    let route = CGMutablePath(); route.move(to: CGPoint(x: 120, y: 140)); route.addCurve(to: CGPoint(x: 470, y: 520), control1: CGPoint(x: 420, y: 120), control2: CGPoint(x: 220, y: 480))
    stroke(route, 54, rgb(0x1A1A1A))
    fill(circle(CGPoint(x: 120, y: 140), 52), rgb(0x1A1A1A)); fill(circle(CGPoint(x: 120, y: 140), 22), rgb(0xFFE14D))
    ctx.saveGState(); ctx.translateBy(x: 760, y: 790); ctx.rotate(by: -0.3)
    let R: CGFloat = 400
    shadow(70, rgb(0x7A4A00, 0.5)) { fill(circle(.zero, R), rgb(0x16161A)) }
    ctx.saveGState(); ctx.setStrokeColor(white(0.08)); ctx.setLineWidth(6)
    for r in stride(from: 380 as CGFloat, through: 210, by: -28) { ctx.addPath(circle(.zero, r)); ctx.strokePath() }
    ctx.restoreGState()
    // 光の筋
    ctx.saveGState(); ctx.addPath(circle(.zero, R)); ctx.clip()
    let sheen = CGMutablePath(); sheen.move(to: .zero); sheen.addArc(center: .zero, radius: R, startAngle: -2.6, endAngle: -2.2, clockwise: false); sheen.closeSubpath()
    fill(sheen, white(0.12)); ctx.restoreGState()
    // ラベル（顔）
    fill(circle(.zero, 190), rgb(0xFF4F7B))
    face(at: CGPoint(x: 0, y: -10), scale: 0.72, ink: white(), cheek: rgb(0xFFD0DC, 0.6))
    ctx.restoreGState()

// D. 足あとくん：靴（スニーカー）に顔。音符が飛ぶ。左下からのぞく。紫〜青
case "sneaker":
    fillBG([rgb(0x8E7BFF), rgb(0x5B5CF0), rgb(0x3036C9)])
    radial([white(0.3), white(0)], CGPoint(x: 120, y: 100), 500)
    // 音符
    for (p, s, r) in [(CGPoint(x: 700, y: 220), 1.0 as CGFloat, 0.2 as CGFloat), (CGPoint(x: 880, y: 420), 0.7, -0.15)] {
        ctx.saveGState(); ctx.translateBy(x: p.x, y: p.y); ctx.rotate(by: r); ctx.scaleBy(x: s, y: s)
        fill(ellipse(CGRect(x: -70, y: 40, width: 110, height: 86)), white(0.9))
        fill(CGPath(roundedRect: CGRect(x: 18, y: -150, width: 26, height: 240), cornerWidth: 13, cornerHeight: 13, transform: nil), white(0.9))
        let f = CGMutablePath(); f.move(to: CGPoint(x: 30, y: -150)); f.addCurve(to: CGPoint(x: 120, y: -40), control1: CGPoint(x: 110, y: -130), control2: CGPoint(x: 140, y: -90))
        stroke(f, 24, white(0.9)); ctx.restoreGState()
    }
    ctx.saveGState(); ctx.translateBy(x: 400, y: 790); ctx.rotate(by: 0.1); ctx.scaleBy(x: 1.15, y: 1.15)
    // 靴の形（つま先が右）
    let shoe = CGMutablePath()
    shoe.move(to: CGPoint(x: -460, y: 200))
    shoe.addLine(to: CGPoint(x: -460, y: -230))
    shoe.addCurve(to: CGPoint(x: -120, y: -300), control1: CGPoint(x: -400, y: -330), control2: CGPoint(x: -200, y: -320))
    shoe.addCurve(to: CGPoint(x: 120, y: -80), control1: CGPoint(x: -20, y: -280), control2: CGPoint(x: 20, y: -110))
    shoe.addCurve(to: CGPoint(x: 460, y: 60), control1: CGPoint(x: 300, y: -40), control2: CGPoint(x: 460, y: -40))
    shoe.addLine(to: CGPoint(x: 460, y: 200)); shoe.closeSubpath()
    shadow(70, rgb(0x14105A, 0.5)) { fill(shoe, white()) }
    // ソール
    fill(CGPath(roundedRect: CGRect(x: -480, y: 110, width: 960, height: 120), cornerWidth: 60, cornerHeight: 60, transform: nil), rgb(0xFF5C8A))
    // 靴ひも
    for i in 0..<3 { let y = CGFloat(-210 + i * 50); let p = CGMutablePath(); p.move(to: CGPoint(x: -90 + CGFloat(i) * 40, y: y)); p.addLine(to: CGPoint(x: 10 + CGFloat(i) * 40, y: y + 34)); stroke(p, 18, rgb(0x5B5CF0)) }
    face(at: CGPoint(x: 230, y: -10), scale: 0.95, ink: rgb(0x2A1F7A), cheek: rgb(0xFF5C8A, 0.45))
    ctx.restoreGState()

// E. ヘッドホンくん：ヘッドホンそのものが顔。耳あてが目。夜の地図
case "headphones":
    fillBG([rgb(0x1B2550), rgb(0x0A0F2A)])
    mapRoads(0.06)
    let route = CGMutablePath(); route.move(to: CGPoint(x: 100, y: 160)); route.addCurve(to: CGPoint(x: 520, y: 360), control1: CGPoint(x: 380, y: 100), control2: CGPoint(x: 300, y: 400))
    gradientStroke(route, 46, [rgb(0x19E3E0), rgb(0x6C8BFF)], CGPoint(x: 100, y: 160), CGPoint(x: 520, y: 360))
    fill(circle(CGPoint(x: 100, y: 160), 40), rgb(0x19E3E0))
    ctx.saveGState(); ctx.translateBy(x: 620, y: 700); ctx.rotate(by: -0.22); ctx.scaleBy(x: 0.82, y: 0.82)
    let band = CGMutablePath(); band.addArc(center: CGPoint(x: 0, y: 40), radius: 380, startAngle: .pi * 1.05, endAngle: .pi * 1.95, clockwise: false)
    shadow(60, rgb(0x000000, 0.6)) { stroke(band, 90, rgb(0xFFD1E0)) }
    stroke(band, 40, rgb(0xFF8FB4))
    for x in [-330, 330] as [CGFloat] {
        let cup = CGPath(roundedRect: CGRect(x: x - 150, y: -40, width: 300, height: 380), cornerWidth: 140, cornerHeight: 140, transform: nil)
        shadow(60, rgb(0x000000, 0.6)) { fill(cup, rgb(0xFF6F9C)) }
        fill(CGPath(roundedRect: CGRect(x: x - 105, y: 10, width: 210, height: 280), cornerWidth: 100, cornerHeight: 100, transform: nil), white())
    }
    // 目と口は耳あての中
    let ink = rgb(0x2A0F2E)
    fill(ellipse(CGRect(x: -356, y: 90, width: 52, height: 78)), ink)
    fill(ellipse(CGRect(x: 304, y: 90, width: 52, height: 78)), ink)
    let m = CGMutablePath(); m.addArc(center: CGPoint(x: 0, y: 150), radius: 70, startAngle: .pi * 0.2, endAngle: .pi * 0.8, clockwise: false)
    stroke(m, 26, white())
    ctx.restoreGState()

// F. 今のアイコンの流れ（点くん）を、夕焼けの色で
case "dot-sunset":
    fillBG([rgb(0xFFD08A), rgb(0xFF8F6B), rgb(0xE5537A)])
    mapRoads(0.2)
    let route = CGMutablePath(); route.move(to: CGPoint(x: 150, y: 175)); route.addCurve(to: CGPoint(x: 370, y: 460), control1: CGPoint(x: 330, y: 200), control2: CGPoint(x: 230, y: 400))
    route.addCurve(to: CGPoint(x: 640, y: 700), control1: CGPoint(x: 500, y: 515), control2: CGPoint(x: 560, y: 560))
    stroke(route, 96, white()); gradientStroke(route, 58, [rgb(0xFFE36B), rgb(0xFF6A88)], CGPoint(x: 150, y: 175), CGPoint(x: 640, y: 700))
    fill(circle(CGPoint(x: 150, y: 175), 66), white()); fill(circle(CGPoint(x: 150, y: 175), 38), rgb(0xFFC94D))
    ctx.saveGState(); ctx.translateBy(x: 760, y: 850); ctx.rotate(by: -0.36)
    let R: CGFloat = 330
    shadow(60, rgb(0x7A1F3D, 0.45)) { fill(circle(.zero, R), white()) }
    let band = CGMutablePath(); band.addArc(center: .zero, radius: R + 58, startAngle: .pi * 1.12, endAngle: .pi * 1.97, clockwise: false)
    stroke(band, 46, rgb(0x3B2A7A))
    fill(CGPath(roundedRect: CGRect(x: -414, y: -232, width: 124, height: 204), cornerWidth: 54, cornerHeight: 54, transform: nil), rgb(0x3B2A7A))
    face(at: CGPoint(x: -40, y: -60), ink: rgb(0x3B2A7A), cheek: rgb(0xFF6A88, 0.45))
    ctx.restoreGState()


// G. カタツムリくん：殻がレコードのうず。歩いたあと（光る跡）が道になる。キャラクター
case "snail":
    fillBG([rgb(0xBFF5E6), rgb(0x6FD8C4), rgb(0x2AA79B)])
    // 光る跡
    let trail = CGMutablePath(); trail.move(to: CGPoint(x: -40, y: 300)); trail.addCurve(to: CGPoint(x: 430, y: 780), control1: CGPoint(x: 300, y: 260), control2: CGPoint(x: 140, y: 760))
    stroke(trail, 120, white(0.35)); stroke(trail, 50, white(0.85))
    ctx.saveGState(); ctx.translateBy(x: 500, y: 700); ctx.rotate(by: -0.08); ctx.scaleBy(x: 0.82, y: 0.82)
    // 体
    let body = CGMutablePath()
    body.move(to: CGPoint(x: -360, y: 230)); body.addLine(to: CGPoint(x: 420, y: 230))
    body.addCurve(to: CGPoint(x: 440, y: -150), control1: CGPoint(x: 520, y: 230), control2: CGPoint(x: 520, y: -150))
    body.addCurve(to: CGPoint(x: 240, y: 90), control1: CGPoint(x: 340, y: -150), control2: CGPoint(x: 300, y: 60))
    body.addLine(to: CGPoint(x: -360, y: 120)); body.closeSubpath()
    shadow(60, rgb(0x0B5C55, 0.45)) { fill(body, rgb(0xFFF4D6)) }
    // 触角
    for (x, dx) in [(380 as CGFloat, -40 as CGFloat), (470, 30)] {
        let a = CGMutablePath(); a.move(to: CGPoint(x: x, y: -120)); a.addLine(to: CGPoint(x: x + dx, y: -280)); stroke(a, 20, rgb(0xFFF4D6))
        fill(circle(CGPoint(x: x + dx, y: -290), 26), rgb(0xFFF4D6))
    }
    face(at: CGPoint(x: 440, y: 20), scale: 0.5, ink: rgb(0x3A2A1A), cheek: rgb(0xFF8FA3, 0.6))
    // 殻（レコード）
    shadow(60, rgb(0x0B5C55, 0.5)) { fill(circle(CGPoint(x: -20, y: -60), 300), rgb(0x1A1A22)) }
    ctx.saveGState(); ctx.setStrokeColor(white(0.1)); ctx.setLineWidth(6)
    for r in stride(from: 280 as CGFloat, through: 140, by: -26) { ctx.addPath(circle(CGPoint(x: -20, y: -60), r)); ctx.strokePath() }
    ctx.restoreGState()
    fill(circle(CGPoint(x: -20, y: -60), 110), rgb(0xFF6F91)); fill(circle(CGPoint(x: -20, y: -60), 22), rgb(0x1A1A22))
    ctx.restoreGState()

// H. カセットくん：カセットテープの顔（2つのリールが目）。テープが道になる。キャラクター
case "cassette":
    fillBG([rgb(0xFF9A5A), rgb(0xFF5E62)])
    let tape = CGMutablePath(); tape.move(to: CGPoint(x: 100, y: 120)); tape.addCurve(to: CGPoint(x: 470, y: 470), control1: CGPoint(x: 420, y: 80), control2: CGPoint(x: 200, y: 460))
    stroke(tape, 40, rgb(0x3B1F1A))
    fill(circle(CGPoint(x: 100, y: 120), 44), rgb(0x3B1F1A))
    ctx.saveGState(); ctx.translateBy(x: 690, y: 780); ctx.rotate(by: -0.2)
    let shell = CGPath(roundedRect: CGRect(x: -440, y: -300, width: 880, height: 580), cornerWidth: 70, cornerHeight: 70, transform: nil)
    shadow(70, rgb(0x6A1A1A, 0.5)) { fill(shell, rgb(0xFFF2E0)) }
    fill(CGPath(roundedRect: CGRect(x: -360, y: -230, width: 720, height: 330), cornerWidth: 40, cornerHeight: 40, transform: nil), rgb(0x2E2A3A))
    for x in [-170, 170] as [CGFloat] {
        fill(circle(CGPoint(x: x, y: -70), 105), white()); fill(circle(CGPoint(x: x, y: -70), 60), rgb(0x2E2A3A))
        fill(circle(CGPoint(x: x + 14, y: -84), 20), white())
    }
    let m = CGMutablePath(); m.addArc(center: CGPoint(x: 0, y: 150), radius: 70, startAngle: .pi * 0.2, endAngle: .pi * 0.8, clockwise: false)
    stroke(m, 26, rgb(0x2E2A3A))
    fill(ellipse(CGRect(x: -330, y: 140, width: 90, height: 50)), rgb(0xFF6F91, 0.5)); fill(ellipse(CGRect(x: 240, y: 140, width: 90, height: 50)), rgb(0xFF6F91, 0.5))
    ctx.restoreGState()

// I. ふたごイヤホン：左右のイヤホンが並んで歩く。キャラクター2人
case "earbuds":
    fillBG([rgb(0xE9E4FF), rgb(0xB9A8FF), rgb(0x7E6BF2)])
    let path = CGMutablePath(); path.move(to: CGPoint(x: 80, y: 160)); path.addCurve(to: CGPoint(x: 600, y: 240), control1: CGPoint(x: 300, y: 80), control2: CGPoint(x: 420, y: 300))
    ctx.saveGState(); ctx.setLineDash(phase: 0, lengths: [2, 56]); stroke(path, 36, white()); ctx.restoreGState()
    for (cx, rot, k) in [(440 as CGFloat, -0.16 as CGFloat, 1.25 as CGFloat), (790, 0.1, 1.35)] {
        ctx.saveGState(); ctx.translateBy(x: cx, y: 660); ctx.rotate(by: rot); ctx.scaleBy(x: k, y: k)
        let stem = CGPath(roundedRect: CGRect(x: -55, y: 40, width: 110, height: 360), cornerWidth: 55, cornerHeight: 55, transform: nil)
        shadow(50, rgb(0x2B1A80, 0.45)) { fill(stem, white()); fill(ellipse(CGRect(x: -170, y: -200, width: 330, height: 300)), white()) }
        fill(ellipse(CGRect(x: -170, y: -200, width: 330, height: 300)), white())
        fill(ellipse(CGRect(x: -150, y: -175, width: 110, height: 90)), rgb(0x3A2E7A, 0.85))
        face(at: CGPoint(x: 30, y: -40), scale: 0.5, ink: rgb(0x3A2E7A), cheek: rgb(0xFF8FB4, 0.6))
        ctx.restoreGState()
    }

// J. 音符の足あと：キャラクターなしの図案。足あとが音符になって並ぶ
case "footnotes":
    fillBG([rgb(0x101828), rgb(0x1D2B53)])
    radial([rgb(0x4F7CFF, 0.35), rgb(0x4F7CFF, 0)], CGPoint(x: 800, y: 260), 600)
    let steps: [(CGPoint, CGFloat, Bool)] = [(CGPoint(x: 200, y: 860), -0.45, false), (CGPoint(x: 380, y: 700), -0.5, true), (CGPoint(x: 540, y: 540), -0.55, false), (CGPoint(x: 720, y: 400), -0.6, true)]
    for (i, (p, r, flip)) in steps.enumerated() {
        let a = 0.45 + 0.18 * CGFloat(i)
        ctx.saveGState(); ctx.translateBy(x: p.x, y: p.y); ctx.rotate(by: r); if flip { ctx.translateBy(x: 70, y: 0) }
        let color = i == steps.count - 1 ? rgb(0x37E2D5) : white(a)
        fill(ellipse(CGRect(x: -70, y: 10, width: 140, height: 110)), color)
        fill(CGPath(roundedRect: CGRect(x: 40, y: -230, width: 30, height: 290), cornerWidth: 15, cornerHeight: 15, transform: nil), color)
        let f = CGMutablePath(); f.move(to: CGPoint(x: 55, y: -230)); f.addCurve(to: CGPoint(x: 150, y: -110), control1: CGPoint(x: 140, y: -210), control2: CGPoint(x: 170, y: -160))
        stroke(f, 28, color)
        ctx.restoreGState()
    }

// K. 音の波の道：キャラクターなしの図案。波形が道になって地図を横切る
case "waveroad":
    fillBG([rgb(0xF6F1E7), rgb(0xE9E1D0)])
    mapRoadsColor(rgb(0xD8CDB6))
    let road = CGMutablePath(); road.move(to: CGPoint(x: -40, y: 700))
    var x: CGFloat = -40
    var up = true
    while x < 1080 {
        let amp: CGFloat = x > 300 && x < 760 ? 190 : 60
        road.addCurve(to: CGPoint(x: x + 120, y: 700 - (x + 120) * 0.38), control1: CGPoint(x: x + 40, y: 700 - x * 0.38 + (up ? -amp : amp)), control2: CGPoint(x: x + 80, y: 700 - (x + 120) * 0.38 + (up ? -amp : amp)))
        x += 120; up.toggle()
    }
    stroke(road, 80, white())
    gradientStroke(road, 48, [rgb(0x0038FD), rgb(0x10DFE6), rgb(0xFF4F7B)], CGPoint(x: 0, y: 700), CGPoint(x: 1024, y: 300))
    fill(circle(CGPoint(x: 540, y: 490), 92), white()); fill(circle(CGPoint(x: 540, y: 490), 60), rgb(0x1F7EF3))

// L. シール風の点くん：紙の地図にシールを貼ったような質感（白いふち・平らな色）
case "sticker":
    fillBG([rgb(0xFFF8EC), rgb(0xF5EBD8)])
    mapRoadsColor(rgb(0xEADBC0))
    let route = CGMutablePath(); route.move(to: CGPoint(x: 140, y: 200)); route.addCurve(to: CGPoint(x: 560, y: 560), control1: CGPoint(x: 460, y: 160), control2: CGPoint(x: 260, y: 560))
    ctx.saveGState(); ctx.setLineDash(phase: 0, lengths: [70, 40]); stroke(route, 40, rgb(0xFF6B4A)); ctx.restoreGState()
    fill(circle(CGPoint(x: 140, y: 200), 46), rgb(0xFF6B4A))
    ctx.saveGState(); ctx.translateBy(x: 740, y: 780); ctx.rotate(by: -0.2)
    shadow(30, rgb(0x6B4A1A, 0.3), dx: 0, dy: 12) { fill(circle(.zero, 350), white()) }
    fill(circle(.zero, 300), rgb(0x2F6BFF))
    let band = CGMutablePath(); band.addArc(center: .zero, radius: 300, startAngle: .pi * 1.1, endAngle: .pi * 1.9, clockwise: false)
    stroke(band, 50, rgb(0xFFD23F))
    fill(CGPath(roundedRect: CGRect(x: -350, y: -190, width: 110, height: 180), cornerWidth: 50, cornerHeight: 50, transform: nil), rgb(0xFFD23F))
    face(at: CGPoint(x: -10, y: -20), scale: 0.95, ink: white(), cheek: rgb(0xFF8FA3, 0.7))
    ctx.restoreGState()


// MARK: 点くんの仲間

// 点くん・ミント（ミントの地図に、珊瑚色のヘッドホン）
case "dot-mint":
    let p = Palette(bg: [rgb(0xD8FFF0), rgb(0x7EE6C6), rgb(0x2FBF9E)], glow: white(0.5), roads: white(0.28),
                    route: [rgb(0x0E8C76), rgb(0x0B6E8C)], accent: rgb(0xFF6F61), ink: rgb(0x0B3D3A), cheek: rgb(0xFF8F80, 0.5), shadow: rgb(0x0B5C55, 0.4))
    background(p); walkedRoute(dotRoute(), from: CGPoint(x: 150, y: 175), to: CGPoint(x: 640, y: 700), p)
    drawDot(p, center: CGPoint(x: 760, y: 850), angle: -0.36)

// 点くん・夜（紺の地図に光る道。ヘッドホンは黄色）
case "dot-night":
    let p = Palette(bg: [rgb(0x1C2A6B), rgb(0x0A1033)], glow: rgb(0x3D6BFF, 0.5), roads: white(0.07),
                    route: [rgb(0x19E3E0), rgb(0x6C8BFF)], accent: rgb(0xFFD23F), ink: rgb(0x0B1E5B), cheek: rgb(0xFF7A9C, 0.45), shadow: rgb(0x000000, 0.6))
    background(p)
    let r = dotRoute(); stroke(r, 140, rgb(0x19E3E0, 0.18))
    walkedRoute(r, from: CGPoint(x: 150, y: 175), to: CGPoint(x: 640, y: 700), p)
    drawDot(p, center: CGPoint(x: 760, y: 850), angle: -0.36)

// 点くん・アップ（顔を大きく、ウインク。道は上から細く）
case "dot-close":
    let p = Palette(bg: [rgb(0x63C1FF), rgb(0x1E6DFF), rgb(0x0A3FE0)], glow: white(0.35), roads: white(0.16),
                    route: [rgb(0x19E3E0), rgb(0x0D6BFF)], accent: rgb(0xF23D6E), ink: rgb(0x0B1E5B), cheek: rgb(0xFF7A9C, 0.45), shadow: rgb(0x001A66, 0.45))
    background(p)
    let r = CGMutablePath(); r.move(to: CGPoint(x: 330, y: 90)); r.addCurve(to: CGPoint(x: 470, y: 400), control1: CGPoint(x: 520, y: 140), control2: CGPoint(x: 330, y: 330))
    walkedRoute(r, from: CGPoint(x: 330, y: 90), to: CGPoint(x: 470, y: 400), p, width: 46)
    drawDot(p, center: CGPoint(x: 700, y: 860), angle: -0.3, scale: 1.22, wink: true)

// 点くん・音符つき（ヘッドホンから音符が出る。夕方の色）
case "dot-notes":
    let p = Palette(bg: [rgb(0xFFE2A8), rgb(0xFFA57A), rgb(0xFF6F8E)], glow: white(0.45), roads: white(0.22),
                    route: [rgb(0xFF6F8E), rgb(0x8B5CF6)], accent: rgb(0x5B3CC4), ink: rgb(0x3B2A7A), cheek: rgb(0xFF6A88, 0.45), shadow: rgb(0x7A1F3D, 0.45))
    background(p); walkedRoute(dotRoute(), from: CGPoint(x: 150, y: 175), to: CGPoint(x: 640, y: 700), p)
    note(at: CGPoint(x: 820, y: 230), scale: 0.95, angle: 0.18, white(0.95))
    note(at: CGPoint(x: 940, y: 400), scale: 0.6, angle: -0.12, white(0.85))
    drawDot(p, center: CGPoint(x: 760, y: 850), angle: -0.36)

// MARK: スニーカーくんの仲間

// スニーカーくん・地図（地図の上を歩いてきた道。オレンジ）
case "sneaker-map":
    let p = Palette(bg: [rgb(0xFFD28A), rgb(0xFF9F4A), rgb(0xFF6B3D)], glow: white(0.4), roads: white(0.22),
                    route: [rgb(0xFFFFFF), rgb(0xFFFFFF)], accent: rgb(0x2F6BFF), ink: rgb(0x6A2A10), cheek: rgb(0xFF6A5A, 0.45), shadow: rgb(0x8A3A10, 0.45))
    background(p)
    let r = CGMutablePath(); r.move(to: CGPoint(x: 820, y: 130)); r.addCurve(to: CGPoint(x: 560, y: 470), control1: CGPoint(x: 560, y: 120), control2: CGPoint(x: 820, y: 420))
    ctx.saveGState(); ctx.setLineDash(phase: 0, lengths: [70, 46]); stroke(r, 40, white(0.95)); ctx.restoreGState()
    fill(circle(CGPoint(x: 820, y: 130), 50), white()); fill(circle(CGPoint(x: 820, y: 130), 24), rgb(0xFF6B3D))
    drawSneaker(p, at: CGPoint(x: 400, y: 790), angle: 0.1, laces: rgb(0x2F6BFF))

// スニーカーくん・音符の砂ぼこり（かかとから音符が舞う。黄色）
case "sneaker-notes":
    let p = Palette(bg: [rgb(0xFFF27A), rgb(0xFFD43B), rgb(0xFFB020)], glow: white(0.5),
                    route: [rgb(0xFFFFFF), rgb(0xFFFFFF)], accent: rgb(0x1F1F2E), ink: rgb(0x1F1F2E), cheek: rgb(0xFF7A6B, 0.5), shadow: rgb(0x8A5A00, 0.4))
    background(p)
    for (c, s, a, al) in [(CGPoint(x: 160, y: 260), 0.75 as CGFloat, -0.2 as CGFloat, 0.5 as CGFloat), (CGPoint(x: 380, y: 150), 1.0, 0.15, 0.75), (CGPoint(x: 640, y: 250), 1.25, -0.1, 1.0)] {
        note(at: c, scale: s, angle: a, rgb(0x1F1F2E, al))
    }
    drawSneaker(p, at: CGPoint(x: 400, y: 790), angle: 0.1, laces: rgb(0xFF5C8A))

// スニーカーくん・ヘッドホン（靴の口にヘッドホンをかけている。紫）
case "sneaker-headphones":
    let p = Palette(bg: [rgb(0x8E7BFF), rgb(0x5B5CF0), rgb(0x3036C9)], glow: white(0.3),
                    route: [rgb(0xFFFFFF), rgb(0xFFFFFF)], accent: rgb(0xFF5C8A), ink: rgb(0x2A1F7A), cheek: rgb(0xFF5C8A, 0.45), shadow: rgb(0x14105A, 0.5))
    background(p)
    let r = CGMutablePath(); r.move(to: CGPoint(x: 900, y: 120)); r.addCurve(to: CGPoint(x: 600, y: 420), control1: CGPoint(x: 640, y: 100), control2: CGPoint(x: 820, y: 400))
    ctx.saveGState(); ctx.setLineDash(phase: 0, lengths: [2, 60]); stroke(r, 36, white(0.9)); ctx.restoreGState()
    drawSneaker(p, at: CGPoint(x: 430, y: 820), angle: 0.1, scale: 1.05, laces: rgb(0xFFD23F), headphones: true)

// MARK: カタツムリくんの仲間

// カタツムリくん・夜（紺に光る跡。殻のラベルは黄色、ヘッドホン付き）
case "snail-night":
    let p = Palette(bg: [rgb(0x1C2A6B), rgb(0x0A1033)], glow: rgb(0x3D6BFF, 0.45), roads: white(0.06),
                    route: [rgb(0x19E3E0)], accent: rgb(0xFFD23F), ink: rgb(0x3A2A1A), cheek: rgb(0xFF8FA3, 0.6), shadow: rgb(0x000000, 0.6), body: rgb(0xFFF4D6))
    background(p)
    let t = CGMutablePath(); t.move(to: CGPoint(x: -40, y: 300)); t.addCurve(to: CGPoint(x: 330, y: 760), control1: CGPoint(x: 300, y: 260), control2: CGPoint(x: 100, y: 740))
    snailTrail(t, rgb(0x19E3E0))
    drawSnail(p, at: CGPoint(x: 520, y: 700), headphones: true)

// カタツムリくん・ピンク（殻は白いレコード、ラベルは青）
case "snail-pink":
    let p = Palette(bg: [rgb(0xFFE3EE), rgb(0xFFA9C6), rgb(0xFF6F9C)], glow: white(0.5),
                    route: [rgb(0xFFFFFF)], accent: rgb(0x2F6BFF), ink: rgb(0x5A1430), cheek: rgb(0xFF6F9C, 0.5), shadow: rgb(0x8A1F4A, 0.4), body: rgb(0xFFF8E8))
    background(p)
    let t = CGMutablePath(); t.move(to: CGPoint(x: -40, y: 300)); t.addCurve(to: CGPoint(x: 330, y: 760), control1: CGPoint(x: 300, y: 260), control2: CGPoint(x: 100, y: 740))
    snailTrail(t)
    drawSnail(p, at: CGPoint(x: 520, y: 700), shell: rgb(0x2B2440))

// カタツムリくん・アップ（顔と殻を大きく。右下からのぞく。ミント）
case "snail-close":
    let p = Palette(bg: [rgb(0xBFF5E6), rgb(0x6FD8C4), rgb(0x2AA79B)], glow: white(0.5),
                    route: [rgb(0xFFFFFF)], accent: rgb(0xFF6F91), ink: rgb(0x3A2A1A), cheek: rgb(0xFF8FA3, 0.6), shadow: rgb(0x0B5C55, 0.45), body: rgb(0xFFF4D6))
    background(p)
    let t = CGMutablePath(); t.move(to: CGPoint(x: 120, y: -40)); t.addCurve(to: CGPoint(x: 360, y: 520), control1: CGPoint(x: 360, y: 140), control2: CGPoint(x: 120, y: 420))
    snailTrail(t)
    drawSnail(p, at: CGPoint(x: 440, y: 740), angle: -0.1, scale: 1.02, headphones: true)


// MARK: 点くん単体（頭から線が出て見えないよう、道を主役から離すか、無くす）

// 青の単色グラデーション。キャラだけ
case "solo-plain":
    let p = blueDot()
    background(Palette(bg: [rgb(0x6CC8FF), rgb(0x2A7BFF), rgb(0x0B3FE0)], glow: white(0.4), route: [], accent: p.accent, ink: p.ink, cheek: p.cheek, shadow: p.shadow))
    drawDot(p, center: CGPoint(x: 700, y: 820), angle: -0.3, scale: 1.1)

// うすい地図だけ（道なし）
case "solo-map":
    let p = blueDot()
    background(Palette(bg: [rgb(0x63C1FF), rgb(0x1E6DFF), rgb(0x0A3FE0)], glow: white(0.35), roads: white(0.16), route: [], accent: p.accent, ink: p.ink, cheek: p.cheek, shadow: p.shadow))
    drawDot(p, center: CGPoint(x: 700, y: 820), angle: -0.3, scale: 1.1)

// 音の波紋：主役の後ろに同心円がひろがる
case "solo-ripple":
    let p = blueDot()
    background(Palette(bg: [rgb(0x63C1FF), rgb(0x1E6DFF), rgb(0x0A3FE0)], glow: white(0.3), route: [], accent: p.accent, ink: p.ink, cheek: p.cheek, shadow: p.shadow))
    for (i, r) in [440, 600, 760, 920].enumerated() {
        ctx.addPath(circle(CGPoint(x: 700, y: 820), CGFloat(r))); ctx.setStrokeColor(white(0.22 - CGFloat(i) * 0.04)); ctx.setLineWidth(34); ctx.strokePath()
    }
    drawDot(p, center: CGPoint(x: 700, y: 820), angle: -0.3, scale: 1.1)

// 浮かぶ音符：左上に音符が2つ
case "solo-notes":
    let p = blueDot()
    background(Palette(bg: [rgb(0x63C1FF), rgb(0x1E6DFF), rgb(0x0A3FE0)], glow: white(0.35), route: [], accent: p.accent, ink: p.ink, cheek: p.cheek, shadow: p.shadow))
    note(at: CGPoint(x: 230, y: 250), scale: 1.25, angle: -0.18, white(0.95))
    note(at: CGPoint(x: 430, y: 150), scale: 0.75, angle: 0.15, white(0.7))
    drawDot(p, center: CGPoint(x: 700, y: 820), angle: -0.3, scale: 1.1)

// 道は背景の上の方を横切るだけ（主役とつながらない）
case "solo-route-top":
    let p = blueDot()
    background(Palette(bg: [rgb(0x63C1FF), rgb(0x1E6DFF), rgb(0x0A3FE0)], glow: white(0.35), roads: white(0.14), route: [rgb(0x19E3E0), rgb(0x0D6BFF)], accent: p.accent, ink: p.ink, cheek: p.cheek, shadow: p.shadow))
    let r = CGMutablePath(); r.move(to: CGPoint(x: -40, y: 330)); r.addCurve(to: CGPoint(x: 1080, y: 150), control1: CGPoint(x: 300, y: 120), control2: CGPoint(x: 640, y: 420))
    stroke(r, 92, white()); gradientStroke(r, 54, [rgb(0x19E3E0), rgb(0x0D6BFF)], CGPoint(x: 0, y: 330), CGPoint(x: 1024, y: 150))
    drawDot(p, center: CGPoint(x: 700, y: 860), angle: -0.3, scale: 1.05)

// 点線の足あと：主役の左を、うしろから歩いてきた点
case "solo-dots":
    let p = blueDot()
    background(Palette(bg: [rgb(0x63C1FF), rgb(0x1E6DFF), rgb(0x0A3FE0)], glow: white(0.35), route: [], accent: p.accent, ink: p.ink, cheek: p.cheek, shadow: p.shadow))
    for (i, c) in [CGPoint(x: 110, y: 160), CGPoint(x: 190, y: 290), CGPoint(x: 230, y: 430), CGPoint(x: 240, y: 570), CGPoint(x: 230, y: 710)].enumerated() {
        fill(circle(c, 22 + CGFloat(i) * 5), white(0.35 + CGFloat(i) * 0.13))
    }
    drawDot(p, center: CGPoint(x: 720, y: 820), angle: -0.3, scale: 1.1)

// やわらかいにじみ（前のアイコンの色のにじみを背景に）
case "solo-blobs":
    let p = blueDot()
    fillBG([rgb(0xE8F2FF), rgb(0xCFE4FF)])
    radial([rgb(0xFFF2DF, 0.95), rgb(0xFFF2DF, 0)], CGPoint(x: 170, y: 120), 460)
    radial([rgb(0x4F9FFD, 0.9), rgb(0x4F9FFD, 0)], CGPoint(x: 1024, y: 0), 560)
    radial([rgb(0x67B8FA, 0.85), rgb(0x67B8FA, 0)], CGPoint(x: 0, y: 520), 380)
    radial([rgb(0x79E0D4, 0.7), rgb(0x79E0D4, 0)], CGPoint(x: 1024, y: 620), 420)
    drawDot(Palette(bg: [], route: [], accent: p.accent, ink: p.ink, cheek: p.cheek, shadow: rgb(0x1F5FD0, 0.35)), center: CGPoint(x: 700, y: 820), angle: -0.3, scale: 1.1)

// 夜空と星：紺の背景に小さな星
case "solo-night":
    let p = Palette(bg: [], route: [], accent: rgb(0xFFD23F), ink: rgb(0x0B1E5B), cheek: rgb(0xFF7A9C, 0.45), shadow: rgb(0x000000, 0.6))
    fillBG([rgb(0x24357F), rgb(0x0A1033)])
    radial([rgb(0x4F7CFF, 0.5), rgb(0x4F7CFF, 0)], CGPoint(x: 700, y: 820), 640)
    for (c, r) in [(CGPoint(x: 160, y: 180), 14 as CGFloat), (CGPoint(x: 330, y: 110), 9), (CGPoint(x: 520, y: 220), 12), (CGPoint(x: 120, y: 420), 8), (CGPoint(x: 260, y: 560), 11), (CGPoint(x: 820, y: 140), 10)] {
        fill(circle(c, r), white(0.85))
    }
    drawDot(p, center: CGPoint(x: 700, y: 820), angle: -0.3, scale: 1.1)


// 全身：主役をまるごと真ん中に
case "solo-center":
    let p = blueDot()
    background(Palette(bg: [rgb(0x6CC8FF), rgb(0x2A7BFF), rgb(0x0B3FE0)], glow: white(0.4), route: [], accent: p.accent, ink: p.ink, cheek: p.cheek, shadow: p.shadow))
    drawDot(p, center: CGPoint(x: 520, y: 580), angle: -0.12, scale: 0.8, bothCups: true)

// 下からのぞく：まっすぐ下から顔を出す
case "solo-bottom":
    let p = blueDot()
    background(Palette(bg: [rgb(0x6CC8FF), rgb(0x2A7BFF), rgb(0x0B3FE0)], glow: white(0.4), roads: white(0.12), route: [], accent: p.accent, ink: p.ink, cheek: p.cheek, shadow: p.shadow))
    drawDot(p, center: CGPoint(x: 512, y: 900), angle: 0, scale: 1.0, bothCups: true)

default:
    fatalError("unknown \(name)")
}

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
