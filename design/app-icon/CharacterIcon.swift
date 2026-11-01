import AppKit
import CoreGraphics

// アプリのアイコン（点くん）を描く。docs/app-icon-design.md の3つのコツに沿う。
// やわらかい色のにじみの上に、ヘッドホンをした点くんが右下から少し傾いてのぞく。
// 使い方: swift design/app-icon/CharacterIcon.swift <light|dark|tinted> <書き出し先.png>
let args = CommandLine.arguments
let variant = args[1]
let out = args[2]
let dark = variant == "dark"
let tinted = variant == "tinted"

let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
// y を下向きに
ctx.translateBy(x: 0, y: S)
ctx.scaleBy(x: 1, y: -1)

func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}
func gray(_ v: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(gray: v, alpha: a) }
func linear(_ c: [CGColor], _ a: CGPoint, _ b: CGPoint) {
    let l = (0..<c.count).map { CGFloat($0) / CGFloat(max(c.count - 1, 1)) }
    ctx.drawLinearGradient(CGGradient(colorsSpace: cs, colors: c as CFArray, locations: l)!, start: a, end: b,
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
/// にじみ（中心が濃く、外へ消える丸）
func blob(_ hex: UInt32, _ alpha: CGFloat, _ p: CGPoint, _ r: CGFloat) {
    ctx.drawRadialGradient(CGGradient(colorsSpace: cs, colors: [rgb(hex, alpha), rgb(hex, 0)] as CFArray, locations: [0, 1])!,
                           startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
}
func fill(_ p: CGPath, _ c: CGColor) { ctx.addPath(p); ctx.setFillColor(c); ctx.fillPath() }
func circle(_ c: CGPoint, _ r: CGFloat) -> CGPath { CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil) }
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil) }
func arc(_ r: CGFloat, _ from: CGFloat, _ to: CGFloat, width: CGFloat, _ c: CGColor) {
    ctx.saveGState(); ctx.setLineCap(.round)
    ctx.addArc(center: .zero, radius: r, startAngle: .pi * from, endAngle: .pi * to, clockwise: false)
    ctx.setLineWidth(width); ctx.setStrokeColor(c); ctx.strokePath(); ctx.restoreGState()
}
func withShadow(_ blur: CGFloat, _ c: CGColor, dx: CGFloat = -10, dy: CGFloat = -18, _ body: () -> Void) {
    ctx.saveGState()
    if !tinted { ctx.setShadow(offset: CGSize(width: dx, height: dy), blur: blur, color: c) }
    body(); ctx.restoreGState()
}

// MARK: 色

struct Colors {
    var face: CGColor, faceShade: CGColor
    var band: CGColor, bandShade: CGColor, cushion: CGColor
    var ink: CGColor, cheek: CGColor?
    var shadow: CGColor
}
let colors: Colors
if tinted {
    // 黒地に白と灰色だけ（iOS が明るさから色を付ける）
    colors = Colors(face: gray(1), faceShade: gray(1), band: gray(0.62), bandShade: gray(0.45), cushion: gray(0.8),
                    ink: gray(0), cheek: nil, shadow: gray(0, 0))
} else if dark {
    colors = Colors(face: rgb(0xF2F5FF), faceShade: rgb(0xC9D6F5), band: rgb(0xFF5C86), bandShade: rgb(0xC92E5C), cushion: rgb(0xFFC2D3),
                    ink: rgb(0x0B1E5B), cheek: rgb(0xFF7A9C, 0.4), shadow: rgb(0x000000, 0.65))
} else {
    colors = Colors(face: gray(1), faceShade: rgb(0xE3EEFF), band: rgb(0xF23D6E), bandShade: rgb(0xC21F50), cushion: rgb(0xFFB3C7),
                    ink: rgb(0x0B1E5B), cheek: rgb(0xFF7A9C, 0.45), shadow: rgb(0x1F5FD0, 0.5))
}

// MARK: 背景（やわらかい色のにじみ）

if tinted {
    ctx.setFillColor(gray(0)); ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
} else if dark {
    linear([rgb(0x0E1838), rgb(0x060A1C)], .zero, CGPoint(x: S, y: S))
    blob(0x2E5BD6, 0.75, CGPoint(x: 1024, y: 0), 600)
    blob(0x1F8FD8, 0.55, CGPoint(x: 0, y: 520), 420)
    blob(0x14B8A6, 0.45, CGPoint(x: 1024, y: 640), 440)
    blob(0x6B5BD6, 0.35, CGPoint(x: 170, y: 120), 420)
    // 主役のうしろを少し明るく（黒い壁紙から浮かせる）
    blob(0x3D6BFF, 0.35, CGPoint(x: 700, y: 820), 520)
} else {
    linear([rgb(0xE8F2FF), rgb(0xCFE4FF)], .zero, CGPoint(x: S, y: S))
    blob(0xFFF2DF, 0.95, CGPoint(x: 170, y: 120), 460)
    blob(0x4F9FFD, 0.9, CGPoint(x: 1024, y: 0), 560)
    blob(0x67B8FA, 0.85, CGPoint(x: 0, y: 520), 380)
    blob(0x79E0D4, 0.7, CGPoint(x: 1024, y: 620), 420)
    // 主役のうしろを青く（白い顔を、明るい背景から浮かせる）
    blob(0x3F8CFF, 0.55, CGPoint(x: 720, y: 860), 560)
}

// MARK: 点くん

let R: CGFloat = 330              // 顔の半径
ctx.translateBy(x: 700, y: 820)
ctx.rotate(by: -0.3)
ctx.scaleBy(x: 1.1, y: 1.1)

// ヘッドホンのバンド（頭のまわり。右の端は画面の外）
// 外側の太い帯・内側の当て布・帯の上の照りの3つで、厚みのある形にする
let bandR = R + 66
withShadow(24, colors.shadow, dx: 0, dy: 8) { arc(bandR, 1.11, 1.98, width: 58, colors.band) }
arc(bandR - 26, 1.22, 1.9, width: 20, colors.bandShade)
if !tinted { arc(bandR + 14, 1.2, 1.55, width: 12, gray(1, 0.35)) }

// 顔
withShadow(60, colors.shadow) { fill(circle(.zero, R), colors.face) }
if !tinted {
    ctx.saveGState(); ctx.addPath(circle(.zero, R)); ctx.clip()
    linear([colors.face, colors.faceShade], CGPoint(x: 0, y: -R), CGPoint(x: 0, y: R))
    ctx.drawRadialGradient(CGGradient(colorsSpace: cs, colors: [gray(1, 0.9), gray(1, 0)] as CFArray, locations: [0, 1])!,
                           startCenter: CGPoint(x: -120, y: -200), startRadius: 0,
                           endCenter: CGPoint(x: -120, y: -200), endRadius: 260, options: [])
    ctx.restoreGState()
}

// 耳あて（左だけ。頭の横に沿うように少し傾け、頭の側にクッションを付ける）
let theta: CGFloat = .pi * 1.05
ctx.saveGState()
ctx.translateBy(x: cos(theta) * (R + 26), y: sin(theta) * (R + 26))
ctx.rotate(by: theta - .pi)
let shell = rounded(CGRect(x: -78, y: -122, width: 132, height: 244), 62)
withShadow(26, colors.shadow, dx: 0, dy: 10) { fill(shell, colors.band) }
// 外側のふくらみの照り
if !tinted { fill(rounded(CGRect(x: -58, y: -92, width: 44, height: 150), 22), gray(1, 0.3)) }
// クッション（頭に当たる側）
fill(rounded(CGRect(x: 30, y: -104, width: 58, height: 208), 29), colors.cushion)
ctx.restoreGState()

// 目・口・ほっぺ
ctx.saveGState()
ctx.translateBy(x: -40, y: -60)
ctx.setFillColor(colors.ink)
ctx.fillEllipse(in: CGRect(x: -106, y: -39, width: 52, height: 78))
ctx.fillEllipse(in: CGRect(x: 54, y: -39, width: 52, height: 78))
if let cheek = colors.cheek {
    ctx.setFillColor(cheek)
    ctx.fillEllipse(in: CGRect(x: -168, y: 34, width: 74, height: 44))
    ctx.fillEllipse(in: CGRect(x: 94, y: 34, width: 74, height: 44))
}
ctx.setLineCap(.round); ctx.setLineWidth(22); ctx.setStrokeColor(colors.ink)
ctx.addArc(center: CGPoint(x: 0, y: 50), radius: 46, startAngle: .pi * 0.18, endAngle: .pi * 0.82, clockwise: false)
ctx.strokePath()
ctx.restoreGState()

// 書き出し
let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
