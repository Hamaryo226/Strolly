// Footnote のアプリアイコン（1024px）。足あとの形の符頭をもつ8分音符を、真ん中に1つ。
// ふつう・ダーク・色付きの3枚を書き出す:
//   swift scripts/draw-app-icon.swift SoundWalk/Assets.xcassets/AppIcon.appiconset
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum Variant: String { case light, dark, tinted }

let size: CGFloat = 1024
let rgb = CGColorSpace(name: CGColorSpace.displayP3)!

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: rgb, components: [CGFloat((hex >> 16) & 0xff) / 255, CGFloat((hex >> 8) & 0xff) / 255,
                                           CGFloat(hex & 0xff) / 255, a])!
}

/// 記号の部品（上が y=0）。dx・dy で全体をずらす。部品ごとに塗る（重なりで穴が空かないように）
func glyph(dx: CGFloat, dy: CGFloat) -> [CGPath] {
    let center = CGPoint(x: 430 + dx, y: 690 + dy)
    let rx: CGFloat = 150, ry: CGFloat = 110
    let t = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: -22 * .pi / 180)
    // 符頭（足の裏）: 傾けた楕円
    let head = CGPath(ellipseIn: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2), transform: [t])
    // 符幹: 角の丸い棒
    let stem = CGPath(roundedRect: CGRect(x: 500 + dx, y: 210 + dy, width: 70, height: 440),
                      cornerWidth: 35, cornerHeight: 35, transform: nil)
    // 符尾: 太い線の弧
    let flag = CGMutablePath()
    flag.move(to: CGPoint(x: 536 + dx, y: 245 + dy))
    flag.addCurve(to: CGPoint(x: 700 + dx, y: 560 + dy),
                  control1: CGPoint(x: 690 + dx, y: 290 + dy), control2: CGPoint(x: 790 + dx, y: 420 + dy))
    let flagShape = flag.copy(strokingWithWidth: 66, lineCap: .round, lineJoin: .round, miterLimit: 10)
    // 足の指: 符頭の左上の縁に沿って、少しだけ離して3つ（上ほど大きい）
    let gap: CGFloat = 20
    let toes = [(250.0, 42.0), (222.0, 34.0), (197.0, 27.0)].map { degrees, r -> CGPath in
        let a = CGFloat(degrees) * .pi / 180
        let c = CGPoint(x: (rx + gap + r) * cos(a), y: (ry + gap + r) * sin(a)).applying(t)
        return CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2), transform: nil)
    }
    return [head, stem, flagShape] + toes
}

func render(_ variant: Variant, to url: URL) {
    // ふつうのアイコンは透明を持たない（App Store が受け付けない）。ダーク・色付きは背景を透明にする
    let alpha: CGImageAlphaInfo = variant == .light ? .noneSkipLast : .premultipliedLast
    let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                        space: rgb, bitmapInfo: alpha.rawValue)!
    // 上を y=0 にする
    ctx.translateBy(x: 0, y: size)
    ctx.scaleBy(x: 1, y: -1)
    let full = CGRect(x: 0, y: 0, width: size, height: size)

    // 背景
    switch variant {
    case .light:
        let g = CGGradient(colorsSpace: rgb, colors: [color(0x4A3BC4), color(0x2F6FC0), color(0x14B3AE)] as CFArray,
                           locations: [0, 0.5, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: size), options: [])
    case .dark, .tinted:
        break // 透明（iOS が暗い背景を敷く）
    }

    // 記号（見た目の真ん中に来るよう、少し右へ）
    let parts = glyph(dx: 30, dy: -6)

    ctx.saveGState()
    if variant == .light {
        ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 36, color: color(0x10104A, 0.35))
    }
    // 部品を1枚にまとめてから影を付ける（部品ごとに影が重ならないように）
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    switch variant {
    case .light, .tinted:
        // 色付きのアイコンは白一色で描く（iOS が色を付ける）
        ctx.setFillColor(color(0xFFFFFF))
        for part in parts { ctx.addPath(part); ctx.fillPath() }
    case .dark:
        // 暗い背景の上は、紫から明るい青緑への色の記号
        // 部品を白で描いてから、描いた所だけに色を重ねる（まとめて切り抜くと、重なりで穴が空く）
        ctx.setFillColor(color(0xFFFFFF))
        for part in parts { ctx.addPath(part); ctx.fillPath() }
        ctx.setBlendMode(.sourceIn)
        let g = CGGradient(colorsSpace: rgb, colors: [color(0x8F86FF), color(0x5FE3D8)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: 200), end: CGPoint(x: 0, y: 820), options: [])
    }
    ctx.endTransparencyLayer()
    ctx.restoreGState()
    _ = full

    let image = ctx.makeImage()!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
render(.light, to: out.appendingPathComponent("AppIcon.png"))
render(.dark, to: out.appendingPathComponent("AppIcon-Dark.png"))
render(.tinted, to: out.appendingPathComponent("AppIcon-Tinted.png"))
