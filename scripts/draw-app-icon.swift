// Footnote のアイコンと、アプリの中で使うマーク。
// 元にするデザインは「01 Primary」: やわらかい色の地図の上を、深い青から青緑へ変わる曲線のルートが横切り、真ん中に丸い印。
// 文字・音符・足あとは入れない。1つの決まり（`Spec`: ルートの線・太さ・印の比率・色）から、用途ごとに展開する:
//
//   アプリアイコン（1024px・正方形・透明なし。角丸は iOS が付ける）
//     AppIcon.png         ふつう（Full。地図の背景あり）
//     AppIcon-Dark.png    ダーク（同じ構図。夜の地図の色に置き換え、ルートと印を光らせる）
//     AppIcon-Tinted.png  色付き・モノクロ（Glyph。黒地に、ルートと印だけを白黒の濃淡で。iOS が色を付ける）
//   アプリの中のマーク（Shared/Brand.xcassets。アプリとウィジェットで使う。SwiftUI では `FootnoteLogo`）
//     FootnoteMarkFull     Full: アイコンそのもの（ふつう・ダーク）
//     FootnoteMarkCompact  Compact: 地図の道を省き、地のにじみとルート・印だけ（ふつう・ダーク）。小さく出す所向け
//     FootnoteGlyph        Glyph: ルートと印だけの1色（PDF のベクター。テンプレートとして文字の色で塗る）
//   編集できる元データ（design/app-icon/*.svg）
//
//   swift scripts/draw-app-icon.swift SoundWalk/Assets.xcassets/AppIcon.appiconset Shared/Brand.xcassets design/app-icon
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size: CGFloat = 1024
let space = CGColorSpace(name: CGColorSpace.displayP3)!

struct RGB {
    let r: CGFloat, g: CGFloat, b: CGFloat
    init(_ hex: UInt32) {
        r = CGFloat((hex >> 16) & 0xff) / 255; g = CGFloat((hex >> 8) & 0xff) / 255; b = CGFloat(hex & 0xff) / 255
    }
    init(gray: CGFloat) { r = gray; g = gray; b = gray }
    func cg(_ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
    var hex: String { String(format: "#%02x%02x%02x", Int(r * 255 + 0.5), Int(g * 255 + 0.5), Int(b * 255 + 0.5)) }
}

// MARK: - 決まり（全部の形で共通）

enum Spec {
    /// ルートの中心線（1024 四方、上が y=0。下左から上右へ）。真ん中の印を通る
    static let route: [CGPoint] = [
        CGPoint(x: -50, y: 900), CGPoint(x: 13, y: 827), CGPoint(x: 133, y: 720), CGPoint(x: 267, y: 664),
        CGPoint(x: 400, y: 628), CGPoint(x: 470, y: 572), CGPoint(x: 513, y: 493), CGPoint(x: 587, y: 400),
        CGPoint(x: 693, y: 304), CGPoint(x: 827, y: 250), CGPoint(x: 987, y: 182), CGPoint(x: 1080, y: 120),
    ]
    static let marker = CGPoint(x: 513, y: 493)
    /// ルートの太さ。印・始まりの点の大きさは、すべてこの太さに対する比で決める
    static let lineWidth: CGFloat = 78
    /// 印: 白い縁（光の輪）・青の円・明るい芯の半径（ルートの太さに対する比）
    static let ringRatio: CGFloat = 112 / 78
    static let diskRatio: CGFloat = 84 / 78
    static let coreRatio: CGFloat = 34 / 78
    /// 簡易版の始まりの点の半径（ルートの太さに対する比）
    static let startDotRatio: CGFloat = 0.62
    /// ルートの色（はしからはしへ）: 深い青 → 水色 → 青緑（真ん中）→ 水色 → 深い青
    static let routeStops: [(CGFloat, RGB)] = [(0.0, RGB(0x0038fd)), (0.18, RGB(0x0a86fb)), (0.33, RGB(0x10dfe6)),
                                               (0.5, RGB(0x14f0e0)), (0.66, RGB(0x10e6dc)), (0.82, RGB(0x0a8cfb)),
                                               (1.0, RGB(0x0040fd))]
    /// 簡易版で使うルートの範囲（印からの道のり。手前・先）
    static let glyphBefore: CGFloat = 380
    static let glyphAfter: CGFloat = 350
}

/// 背景の色のにじみ
struct Blob { let x: CGFloat, y: CGFloat, r: CGFloat, color: RGB, alpha: CGFloat }

/// 地図の道（半透明の帯）
struct Road {
    let points: [CGPoint]
    let width: CGFloat
    let alpha: CGFloat
    /// 始まりを薄く消すか（見本の地図は、道の端が丸く切れずに消えていく）
    var fadeStart = false

    var stops: [(CGFloat, CGFloat)] { [(0, fadeStart ? 0 : alpha), (0.22, alpha), (1, alpha)] }
}

let roads: [Road] = [
    // 左上から右下へ斜めに下る道（ルートと印の下をくぐる）
    Road(points: [CGPoint(x: 80, y: 90), CGPoint(x: 267, y: 467), CGPoint(x: 360, y: 660), CGPoint(x: 533, y: 1060)],
         width: 28, alpha: 0.5, fadeStart: true),
    Road(points: [CGPoint(x: 287, y: -20), CGPoint(x: 347, y: 133), CGPoint(x: 420, y: 280), CGPoint(x: 513, y: 493)],
         width: 26, alpha: 0.5),
    Road(points: [CGPoint(x: 527, y: -20), CGPoint(x: 627, y: 147), CGPoint(x: 747, y: 333), CGPoint(x: 853, y: 453),
                  CGPoint(x: 1060, y: 560)], width: 32, alpha: 0.55),
    Road(points: [CGPoint(x: 513, y: 493), CGPoint(x: 613, y: 547), CGPoint(x: 747, y: 733), CGPoint(x: 853, y: 907),
                  CGPoint(x: 933, y: 1060)], width: 28, alpha: 0.5),
    Road(points: [CGPoint(x: 230, y: 680), CGPoint(x: 290, y: 920), CGPoint(x: 307, y: 1060)], width: 22, alpha: 0.4),
    // 左から右へゆるく上る道（上の1本は斜めの道に突き当たって終わる）
    Road(points: [CGPoint(x: 40, y: 345), CGPoint(x: 230, y: 287), CGPoint(x: 395, y: 236)], width: 20, alpha: 0.45,
         fadeStart: true),
    Road(points: [CGPoint(x: -20, y: 587), CGPoint(x: 200, y: 520), CGPoint(x: 513, y: 430)], width: 28, alpha: 0.5),
    Road(points: [CGPoint(x: 140, y: 965), CGPoint(x: 600, y: 800), CGPoint(x: 1060, y: 620)], width: 30, alpha: 0.5,
         fadeStart: true),
    Road(points: [CGPoint(x: 480, y: 1030), CGPoint(x: 800, y: 880), CGPoint(x: 1060, y: 760)], width: 26, alpha: 0.45,
         fadeStart: true),
    // 右上の角の、深い青（湖）の岸の明るい弧
    Road(points: [CGPoint(x: 770, y: -30), CGPoint(x: 820, y: 88), CGPoint(x: 907, y: 132), CGPoint(x: 1060, y: 128)],
         width: 30, alpha: 0.38),
]

// MARK: - 色の組（明るい所・暗い所）

struct Palette {
    let base: RGB
    let blobs: [Blob]
    let road: RGB
    /// 道の濃さに掛ける値
    let roadScale: CGFloat
    /// ルートのまわりの光
    let glow: RGB
    let glowAlpha: CGFloat
    /// 印の白い縁と、そのまわりの光
    let ringAlpha: CGFloat
    let ringGlow: RGB
    let ringGlowAlpha: CGFloat

    static let light = Palette(
        base: RGB(0xdfe9ef),
        blobs: [
            Blob(x: 170, y: 120, r: 420, color: RGB(0xfff2df), alpha: 0.95),   // 左上のあたたかい白
            Blob(x: 1024, y: 0, r: 560, color: RGB(0x4f9ffd), alpha: 0.95),    // 右上の青
            Blob(x: 960, y: 40, r: 260, color: RGB(0x2f84fb), alpha: 0.75),    // 右上の角の深い青（湖）
            Blob(x: 0, y: 470, r: 340, color: RGB(0x67b8fa), alpha: 0.9),      // 左の青
            Blob(x: 1024, y: 520, r: 380, color: RGB(0x79cdf4), alpha: 0.75),  // 右の水色
            Blob(x: 980, y: 700, r: 280, color: RGB(0xa7e6db), alpha: 0.7),    // 右下の青緑
            Blob(x: 720, y: 980, r: 400, color: RGB(0xf2ead4), alpha: 0.9),    // 下のあたたかい白
            Blob(x: 90, y: 980, r: 330, color: RGB(0x6fbdf9), alpha: 0.85),    // 左下の青
            Blob(x: 380, y: 880, r: 260, color: RGB(0xa2d8f6), alpha: 0.55),
        ],
        road: RGB(0xffffff), roadScale: 1,
        glow: RGB(0xffffff), glowAlpha: 0.55,
        ringAlpha: 0.92, ringGlow: RGB(0xffffff), ringGlowAlpha: 1)

    /// ダーク（見本「02 Dark」）: 同じ位置のにじみを、深い紺・青・青緑に。左上を少し明るくして黒い背景から浮かせる。
    /// 道は細い光の筋に、ルートは青緑の光をまとわせ、印の縁は白のまま
    static let dark = Palette(
        base: RGB(0x0a1a2f),
        blobs: [
            Blob(x: 170, y: 120, r: 420, color: RGB(0x1d3a5c), alpha: 0.95),
            Blob(x: 1024, y: 0, r: 560, color: RGB(0x123f84), alpha: 0.95),
            Blob(x: 960, y: 40, r: 260, color: RGB(0x0d3170), alpha: 0.8),
            Blob(x: 0, y: 470, r: 340, color: RGB(0x0f3260), alpha: 0.85),
            Blob(x: 1024, y: 520, r: 380, color: RGB(0x0c4458), alpha: 0.85),
            Blob(x: 980, y: 700, r: 280, color: RGB(0x0d5452), alpha: 0.7),
            Blob(x: 720, y: 980, r: 400, color: RGB(0x0e2840), alpha: 0.9),
            Blob(x: 90, y: 980, r: 330, color: RGB(0x0d2e5c), alpha: 0.85),
            Blob(x: 380, y: 880, r: 260, color: RGB(0x123a5e), alpha: 0.55),
        ],
        road: RGB(0x9cc4ec), roadScale: 0.34,
        glow: RGB(0x2ad8ff), glowAlpha: 0.5,
        ringAlpha: 0.96, ringGlow: RGB(0x47e6ff), ringGlowAlpha: 0.85)
}

// MARK: - 線

/// 点を通るなめらかな線（Catmull-Rom を3次ベジェに直す）
func smooth(_ p: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    path.move(to: p[0])
    for i in 0..<(p.count - 1) {
        let (c1, c2) = controls(p, i)
        path.addCurve(to: p[i + 1], control1: c1, control2: c2)
    }
    return path
}

func controls(_ p: [CGPoint], _ i: Int) -> (CGPoint, CGPoint) {
    let p0 = p[max(i - 1, 0)], p1 = p[i], p2 = p[i + 1], p3 = p[min(i + 2, p.count - 1)]
    return (CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
            CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
}

/// ルートの線を細かい点に分ける（簡易版で、印の前後だけを切り出すため）
func sampled(_ p: [CGPoint], perSegment: Int = 80) -> [CGPoint] {
    var out: [CGPoint] = [p[0]]
    for i in 0..<(p.count - 1) {
        let (c1, c2) = controls(p, i)
        let a = p[i], b = p[i + 1]
        for k in 1...perSegment {
            let t = CGFloat(k) / CGFloat(perSegment), u = 1 - t
            out.append(CGPoint(x: u * u * u * a.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * b.x,
                               y: u * u * u * a.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * b.y))
        }
    }
    return out
}

/// 簡易版の形: 印の手前 glyphBefore から先 glyphAfter までのルートを、canvas の中に fill の割合で収めたもの。
/// 曲がり方はふつうのアイコンのルートそのもの。線の太さ・印・始まりの点は Spec の比のまま縮める
struct Glyph {
    let line: [CGPoint]
    let marker: CGPoint
    let scale: CGFloat
    /// 印までの手前の部分の点の数（手前と先を塗り分けるとき）
    let markerIndex: Int
    var lineWidth: CGFloat { Spec.lineWidth * scale }
    var ring: CGFloat { lineWidth * Spec.ringRatio }
    var disk: CGFloat { lineWidth * Spec.diskRatio }
    var core: CGFloat { lineWidth * Spec.coreRatio }
    var startDot: CGFloat { lineWidth * Spec.startDotRatio }
    var start: CGPoint { line.first! }

    init(canvas: CGFloat, fill: CGFloat) {
        let pts = sampled(Spec.route)
        var cumulative: [CGFloat] = [0]
        for (a, b) in zip(pts, pts.dropFirst()) { cumulative.append(cumulative.last! + hypot(b.x - a.x, b.y - a.y)) }
        let m = pts.indices.min { hypot(pts[$0].x - Spec.marker.x, pts[$0].y - Spec.marker.y)
                                 < hypot(pts[$1].x - Spec.marker.x, pts[$1].y - Spec.marker.y) }!
        let from = cumulative[m] - Spec.glyphBefore, to = cumulative[m] + Spec.glyphAfter
        let range = pts.indices.filter { cumulative[$0] >= from && cumulative[$0] <= to }
        let segment = range.map { pts[$0] }
        // 線の太さ・印まで含めた外枠が、canvas の fill の割合に収まるように
        let pad = Spec.lineWidth * Spec.ringRatio
        let minX = segment.map(\.x).min()! - pad, maxX = segment.map(\.x).max()! + pad
        let minY = segment.map(\.y).min()! - pad, maxY = segment.map(\.y).max()! + pad
        let s = canvas * fill / max(maxX - minX, maxY - minY)
        let ox = (canvas - (maxX - minX) * s) / 2 - minX * s
        let oy = (canvas - (maxY - minY) * s) / 2 - minY * s
        func map(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * s + ox, y: p.y * s + oy) }
        line = segment.map(map)
        marker = map(Spec.marker)
        scale = s
        markerIndex = range.firstIndex(of: m) ?? segment.count / 2
    }

    var path: CGPath {
        let p = CGMutablePath()
        p.addLines(between: line)
        return p
    }
}

// MARK: - 描く

/// 描いている絵の、1024 四方に対する倍率（影のぼかしは座標の倍率が効かないので、これを掛ける）
var pixelScale: CGFloat = 1

func makeContext(_ side: Int, opaque: Bool) -> CGContext {
    pixelScale = CGFloat(side) / size
    let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(side))
    ctx.scaleBy(x: CGFloat(side) / size, y: -CGFloat(side) / size)
    ctx.interpolationQuality = .high
    return ctx
}

func drawBackground(_ ctx: CGContext, _ pal: Palette, roads drawRoads: Bool) {
    ctx.setFillColor(pal.base.cg())
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    for b in pal.blobs {
        let g = CGGradient(colorsSpace: space, colors: [b.color.cg(b.alpha), b.color.cg(b.alpha * 0.5), b.color.cg(0)] as CFArray,
                           locations: [0, 0.5, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: b.x, y: b.y), startRadius: 0,
                               endCenter: CGPoint(x: b.x, y: b.y), endRadius: b.r, options: [])
    }
    guard drawRoads else { return }
    // 帯の形で切り抜き、始まりから終わりへの濃さのグラデーションで塗る（端を消えるように）
    for road in roads {
        let band = smooth(road.points).copy(strokingWithWidth: road.width, lineCap: .round, lineJoin: .round, miterLimit: 10)
        let g = CGGradient(colorsSpace: space, colors: road.stops.map { pal.road.cg($0.1 * pal.roadScale) } as CFArray,
                           locations: road.stops.map(\.0))!
        ctx.saveGState()
        ctx.addPath(band)
        ctx.clip()
        ctx.drawLinearGradient(g, start: road.points.first!, end: road.points.last!,
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }
}

let routeGradient = CGGradient(colorsSpace: space, colors: Spec.routeStops.map { $0.1.cg() } as CFArray,
                               locations: Spec.routeStops.map(\.0))!

/// ルート（光・色の線）と印。width・ring などは、ふつうのアイコンでは Spec のまま、簡易版では縮めた値
func drawRoute(_ ctx: CGContext, path: CGPath, width: CGFloat, gradientFrom: CGPoint, gradientTo: CGPoint,
               marker: CGPoint, ring: CGFloat, disk: CGFloat, core: CGFloat, _ pal: Palette, glowScale: CGFloat = 1) {
    // ルートのまわりの光
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 40 * glowScale * pixelScale, color: pal.glow.cg(min(pal.glowAlpha * 1.8, 1)))
    ctx.addPath(path)
    ctx.setLineWidth(width + 34 * glowScale)
    ctx.setLineCap(.round)
    ctx.setStrokeColor(pal.glow.cg(pal.glowAlpha))
    ctx.strokePath()
    ctx.restoreGState()

    // ルート: 線の形で切り抜き、はしからはしへの線形グラデーションで塗る
    ctx.saveGState()
    ctx.addPath(path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10))
    ctx.clip()
    ctx.drawLinearGradient(routeGradient, start: gradientFrom, end: gradientTo,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // 印: 白い縁（光の輪）→ 青の円 → 明るい芯
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 40 * glowScale * pixelScale, color: pal.ringGlow.cg(pal.ringGlowAlpha))
    ctx.setFillColor(RGB(0xffffff).cg(pal.ringAlpha))
    ctx.fillEllipse(in: CGRect(x: marker.x - ring, y: marker.y - ring, width: ring * 2, height: ring * 2))
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: marker.x - disk, y: marker.y - disk, width: disk * 2, height: disk * 2))
    ctx.clip()
    let blue = CGGradient(colorsSpace: space, colors: [RGB(0x62b4fe).cg(), RGB(0x1f7ef3).cg()] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(blue, start: CGPoint(x: marker.x - disk, y: marker.y - disk),
                           end: CGPoint(x: marker.x + disk, y: marker.y + disk), options: [])
    ctx.restoreGState()

    let rim = core * 1.12
    ctx.setFillColor(RGB(0xc8f6ff).cg(0.9))
    ctx.fillEllipse(in: CGRect(x: marker.x - rim, y: marker.y - rim, width: rim * 2, height: rim * 2))
    ctx.setFillColor(RGB(0x7ce8fc).cg())
    ctx.fillEllipse(in: CGRect(x: marker.x - core, y: marker.y - core, width: core * 2, height: core * 2))
}

/// Full（アプリアイコン・アプリの中の Full）
func renderFull(_ pal: Palette, side: Int = 1024) -> CGImage {
    let ctx = makeContext(side, opaque: true)
    drawBackground(ctx, pal, roads: true)
    drawRoute(ctx, path: smooth(Spec.route), width: Spec.lineWidth, gradientFrom: CGPoint(x: 20, y: 900),
              gradientTo: CGPoint(x: 1040, y: 160), marker: Spec.marker, ring: Spec.lineWidth * Spec.ringRatio,
              disk: Spec.lineWidth * Spec.diskRatio, core: Spec.lineWidth * Spec.coreRatio, pal)
    return ctx.makeImage()!
}

/// Compact: 地図の道を省いた地に、簡易版の形（印の前後のルートと始まりの点）を色付きで
func renderCompact(_ pal: Palette, side: Int) -> CGImage {
    let ctx = makeContext(side, opaque: true)
    drawBackground(ctx, pal, roads: false)
    let g = Glyph(canvas: size, fill: 0.74)
    drawRoute(ctx, path: g.path, width: g.lineWidth, gradientFrom: g.line.first!, gradientTo: g.line.last!,
              marker: g.marker, ring: g.ring, disk: g.disk, core: g.core, pal, glowScale: g.scale)
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: g.start.x - g.startDot, y: g.start.y - g.startDot, width: g.startDot * 2, height: g.startDot * 2))
    ctx.clip()
    ctx.drawLinearGradient(routeGradient, start: g.line.first!, end: g.line.last!, options: [.drawsBeforeStartLocation])
    ctx.restoreGState()
    return ctx.makeImage()!
}

/// 1色の簡易版の形を描く（色付きアイコン・Glyph の PDF で共通）。
/// ルートは印の縁の外側だけ（ふつうのアイコンの白い縁の分、印との間を空ける）。印は芯の所を抜いた輪。始まりに点。
/// lead・head は、印の手前と先の濃さ（色付きアイコンでは手前を少し薄くして、進む向きを出す）
func drawMonoGlyph(_ ctx: CGContext, _ g: Glyph, color: (CGFloat) -> CGColor, lead: CGFloat, head: CGFloat) {
    let outside = CGMutablePath()
    outside.addRect(CGRect(x: -size, y: -size, width: size * 3, height: size * 3))
    outside.addEllipse(in: CGRect(x: g.marker.x - g.ring, y: g.marker.y - g.ring, width: g.ring * 2, height: g.ring * 2))
    let leadPath = CGMutablePath(), headPath = CGMutablePath()
    leadPath.addLines(between: Array(g.line[...g.markerIndex]))
    headPath.addLines(between: Array(g.line[g.markerIndex...]))
    for (part, alpha) in [(leadPath, lead), (headPath, head)] {
        ctx.saveGState()
        ctx.addPath(outside)
        ctx.clip(using: .evenOdd)
        ctx.addPath(part)
        ctx.setLineWidth(g.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(color(alpha))
        ctx.strokePath()
        ctx.restoreGState()
    }
    ctx.setFillColor(color(lead))
    ctx.fillEllipse(in: CGRect(x: g.start.x - g.startDot, y: g.start.y - g.startDot, width: g.startDot * 2, height: g.startDot * 2))
    let ring = CGMutablePath()
    ring.addEllipse(in: CGRect(x: g.marker.x - g.disk, y: g.marker.y - g.disk, width: g.disk * 2, height: g.disk * 2))
    ring.addEllipse(in: CGRect(x: g.marker.x - g.core, y: g.marker.y - g.core, width: g.core * 2, height: g.core * 2))
    ctx.addPath(ring)
    ctx.setFillColor(color(head))
    ctx.fillPath(using: .evenOdd)
}

/// 色付き・モノクロのアイコン: 黒地に白黒の濃淡（iOS が明るさを使って色を付ける）
func renderTinted() -> CGImage {
    let ctx = makeContext(1024, opaque: true)
    ctx.setFillColor(RGB(gray: 0).cg())
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    drawMonoGlyph(ctx, Glyph(canvas: size, fill: 0.8), color: { RGB(gray: $0).cg() }, lead: 0.55, head: 1)
    return ctx.makeImage()!
}

/// Glyph の PDF（ベクター。黒1色。アセットはテンプレートにして、文字の色で塗る）
func writeGlyphPDF(to url: URL, points: CGFloat = 64) {
    var box = CGRect(x: 0, y: 0, width: points, height: points)
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    ctx.translateBy(x: 0, y: points)
    ctx.scaleBy(x: points / size, y: -points / size)
    drawMonoGlyph(ctx, Glyph(canvas: size, fill: 0.96), color: { _ in RGB(gray: 0).cg() }, lead: 1, head: 1)
    ctx.endPDFPage()
    ctx.closePDF()
}

func writePNG(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

// MARK: - SVG（編集できる元データ）

func svgPath(_ p: [CGPoint]) -> String {
    var d = String(format: "M%.1f %.1f", p[0].x, p[0].y)
    for i in 0..<(p.count - 1) {
        let (c1, c2) = controls(p, i)
        d += String(format: " C%.1f %.1f %.1f %.1f %.1f %.1f", c1.x, c1.y, c2.x, c2.y, p[i + 1].x, p[i + 1].y)
    }
    return d
}

func polyline(_ p: [CGPoint]) -> String {
    "M" + p.enumerated().filter { $0.offset % 4 == 0 || $0.offset == p.count - 1 }
        .map { String(format: "%.1f %.1f", $0.element.x, $0.element.y) }.joined(separator: " L")
}

func circlePath(_ c: CGPoint, _ r: CGFloat) -> String {
    String(format: "M%.1f %.1f a%.1f %.1f 0 1 0 %.1f 0 a%.1f %.1f 0 1 0 %.1f 0 Z", c.x - r, c.y, r, r, r * 2, r, r, -r * 2)
}

func svgFull(_ pal: Palette, title: String) -> String {
    var s = """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
      <title>\(title)</title>
      <defs>
        <filter id="glow" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="17"/></filter>
        <filter id="markerGlow" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="20"/></filter>
        <linearGradient id="route" gradientUnits="userSpaceOnUse" x1="20" y1="900" x2="1040" y2="160">

    """
    for (loc, c) in Spec.routeStops { s += "      <stop offset=\"\(loc)\" stop-color=\"\(c.hex)\"/>\n" }
    s += """
        </linearGradient>
        <linearGradient id="markerBlue" x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" stop-color="#62b4fe"/><stop offset="1" stop-color="#1f7ef3"/>
        </linearGradient>

    """
    for (i, b) in pal.blobs.enumerated() {
        s += "    <radialGradient id=\"blob\(i)\" gradientUnits=\"userSpaceOnUse\" cx=\"\(b.x)\" cy=\"\(b.y)\" r=\"\(b.r)\">"
        s += "<stop offset=\"0\" stop-color=\"\(b.color.hex)\" stop-opacity=\"\(b.alpha)\"/>"
        s += "<stop offset=\"0.5\" stop-color=\"\(b.color.hex)\" stop-opacity=\"\(b.alpha * 0.5)\"/>"
        s += "<stop offset=\"1\" stop-color=\"\(b.color.hex)\" stop-opacity=\"0\"/></radialGradient>\n"
    }
    for (i, r) in roads.enumerated() {
        let a = r.points.first!, b = r.points.last!
        s += "    <linearGradient id=\"road\(i)\" gradientUnits=\"userSpaceOnUse\" x1=\"\(a.x)\" y1=\"\(a.y)\" x2=\"\(b.x)\" y2=\"\(b.y)\">"
        for (loc, alpha) in r.stops {
            s += "<stop offset=\"\(loc)\" stop-color=\"\(pal.road.hex)\" stop-opacity=\"\(alpha * pal.roadScale)\"/>"
        }
        s += "</linearGradient>\n"
    }
    s += "  </defs>\n  <g id=\"map\">\n    <rect width=\"1024\" height=\"1024\" fill=\"\(pal.base.hex)\"/>\n"
    for i in pal.blobs.indices { s += "    <rect width=\"1024\" height=\"1024\" fill=\"url(#blob\(i))\"/>\n" }
    s += "  </g>\n  <g id=\"roads\" fill=\"none\" stroke-linecap=\"round\">\n"
    for (i, r) in roads.enumerated() {
        s += "    <path d=\"\(svgPath(r.points))\" stroke=\"url(#road\(i))\" stroke-width=\"\(r.width)\"/>\n"
    }
    let d = svgPath(Spec.route), m = Spec.marker, w = Spec.lineWidth
    s += """
      </g>
      <g id="route" fill="none" stroke-linecap="round" stroke-linejoin="round">
        <path d="\(d)" stroke="\(pal.glow.hex)" stroke-opacity="\(pal.glowAlpha)" stroke-width="\(w + 34)" filter="url(#glow)"/>
        <path d="\(d)" stroke="url(#route)" stroke-width="\(w)"/>
      </g>
      <g id="marker">
        <circle cx="\(m.x)" cy="\(m.y)" r="\(w * Spec.ringRatio)" fill="\(pal.ringGlow.hex)" filter="url(#markerGlow)"/>
        <circle cx="\(m.x)" cy="\(m.y)" r="\(w * Spec.ringRatio)" fill="#ffffff" fill-opacity="\(pal.ringAlpha)"/>
        <circle cx="\(m.x)" cy="\(m.y)" r="\(w * Spec.diskRatio)" fill="url(#markerBlue)"/>
        <circle cx="\(m.x)" cy="\(m.y)" r="\(w * Spec.coreRatio * 1.12)" fill="#c8f6ff" fill-opacity="0.9"/>
        <circle cx="\(m.x)" cy="\(m.y)" r="\(w * Spec.coreRatio)" fill="#7ce8fc"/>
      </g>
    </svg>

    """
    return s
}

/// Glyph の SVG（1色。ルートは印の縁の外だけ、印は芯を抜いた輪）
func svgGlyph() -> String {
    let g = Glyph(canvas: size, fill: 0.96)
    let m = g.marker
    return """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
      <title>Footnote glyph</title>
      <defs>
        <mask id="gap"><rect width="1024" height="1024" fill="#fff"/><circle cx="\(m.x)" cy="\(m.y)" r="\(g.ring)" fill="#000"/></mask>
      </defs>
      <path d="\(polyline(g.line))" fill="none" stroke="#000" stroke-width="\(g.lineWidth)" stroke-linecap="round" stroke-linejoin="round" mask="url(#gap)"/>
      <circle cx="\(g.start.x)" cy="\(g.start.y)" r="\(g.startDot)" fill="#000"/>
      <path fill="#000" fill-rule="evenodd" d="\(circlePath(m, g.disk)) \(circlePath(m, g.core))"/>
    </svg>

    """
}

// MARK: - 書き出し

func imageset(light: String, dark: String?, properties: String? = nil) -> String {
    var images = "    { \"filename\" : \"\(light)\", \"idiom\" : \"universal\" }"
    if let dark {
        images += ",\n    { \"appearances\" : [ { \"appearance\" : \"luminosity\", \"value\" : \"dark\" } ], "
            + "\"filename\" : \"\(dark)\", \"idiom\" : \"universal\" }"
    }
    let props = properties.map { ",\n  \"properties\" : { \($0) }" } ?? ""
    return "{\n  \"images\" : [\n\(images)\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\(props)\n}\n"
}

func write(_ text: String, _ url: URL) { try! text.write(to: url, atomically: true, encoding: .utf8) }

let args = CommandLine.arguments
let fm = FileManager.default
let iconDir = URL(fileURLWithPath: args.count > 1 ? args[1] : ".")
writePNG(renderFull(.light), to: iconDir.appendingPathComponent("AppIcon.png"))
writePNG(renderFull(.dark), to: iconDir.appendingPathComponent("AppIcon-Dark.png"))
writePNG(renderTinted(), to: iconDir.appendingPathComponent("AppIcon-Tinted.png"))

if args.count > 2 {
    let brand = URL(fileURLWithPath: args[2])
    try? fm.createDirectory(at: brand, withIntermediateDirectories: true)
    write("{\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n", brand.appendingPathComponent("Contents.json"))

    let full = brand.appendingPathComponent("FootnoteMarkFull.imageset")
    try? fm.createDirectory(at: full, withIntermediateDirectories: true)
    writePNG(renderFull(.light, side: 384), to: full.appendingPathComponent("FootnoteMarkFull.png"))
    writePNG(renderFull(.dark, side: 384), to: full.appendingPathComponent("FootnoteMarkFull-Dark.png"))
    write(imageset(light: "FootnoteMarkFull.png", dark: "FootnoteMarkFull-Dark.png"), full.appendingPathComponent("Contents.json"))

    let compact = brand.appendingPathComponent("FootnoteMarkCompact.imageset")
    try? fm.createDirectory(at: compact, withIntermediateDirectories: true)
    writePNG(renderCompact(.light, side: 192), to: compact.appendingPathComponent("FootnoteMarkCompact.png"))
    writePNG(renderCompact(.dark, side: 192), to: compact.appendingPathComponent("FootnoteMarkCompact-Dark.png"))
    write(imageset(light: "FootnoteMarkCompact.png", dark: "FootnoteMarkCompact-Dark.png"), compact.appendingPathComponent("Contents.json"))

    let glyph = brand.appendingPathComponent("FootnoteGlyph.imageset")
    try? fm.createDirectory(at: glyph, withIntermediateDirectories: true)
    writeGlyphPDF(to: glyph.appendingPathComponent("FootnoteGlyph.pdf"))
    write(imageset(light: "FootnoteGlyph.pdf", dark: nil,
                   properties: "\"preserves-vector-representation\" : true, \"template-rendering-intent\" : \"template\""),
          glyph.appendingPathComponent("Contents.json"))
}

if args.count > 3 {
    let design = URL(fileURLWithPath: args[3])
    try? fm.createDirectory(at: design, withIntermediateDirectories: true)
    write(svgFull(.light, title: "Footnote app icon"), design.appendingPathComponent("AppIcon.svg"))
    write(svgFull(.dark, title: "Footnote app icon (dark)"), design.appendingPathComponent("AppIcon-Dark.svg"))
    write(svgGlyph(), design.appendingPathComponent("FootnoteGlyph.svg"))
}
print("done")
