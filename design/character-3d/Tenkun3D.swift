import AppKit
import SceneKit

// 点くんを立体で組み、いくつかの向きから描いて1枚に並べる（形を確かめる試作）。
// 頭（白い玉）・ヘッドホン（頭の上を通るバンド・左右の耳あて・頭に当たるクッション・つなぎ）・顔（目・ほっぺ・口）。
// 使い方: swift design/character-3d/Tenkun3D.swift <書き出し先.png> [light|dark]
let args = CommandLine.arguments
let out = args.count > 1 ? args[1] : "Tenkun3D.png"
let dark = args.count > 2 && args[2] == "dark"

func rgb(_ h: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}

func material(_ color: NSColor, roughness: CGFloat, clearcoat: CGFloat = 0) -> SCNMaterial {
    let m = SCNMaterial()
    m.lightingModel = .physicallyBased
    m.diffuse.contents = color
    m.roughness.contents = roughness
    m.metalness.contents = 0
    m.clearCoat.contents = clearcoat
    m.clearCoatRoughness.contents = 0.2
    return m
}

// MARK: 寸法（頭の半径を 1 とする）

let headR: CGFloat = 1
let bandInner: CGFloat = 1.07      // バンドの内側（頭から少し浮かせる）
let bandOuter: CGFloat = 1.22
let bandDepth: CGFloat = 0.30      // バンドの幅（前後）
let bandFrom: CGFloat = 10         // バンドの両端の角度（度。0 が右の真横）
let cupX: CGFloat = 1.06           // 耳あての中心（頭の中心から横へ）
let cupR: CGFloat = 0.40
let cupY: CGFloat = -0.02

let character = SCNNode()

// MARK: 頭

let headMat = material(dark ? rgb(0xF2F5FF) : .white, roughness: 0.55)
headMat.emission.contents = rgb(0xE8F0FF, 0.06)
let head = SCNNode(geometry: SCNSphere(radius: headR))
(head.geometry as! SCNSphere).segmentCount = 96
head.geometry?.firstMaterial = headMat
head.scale = SCNVector3(1, 0.97, 0.98)
character.addChildNode(head)

// MARK: 顔（頭の表面に貼る。dir は正面から見た位置 -1〜1）

/// 頭の表面の、正面から見て (x, y) の所に、外向きに node を置く
func onSurface(_ node: SCNNode, x: CGFloat, y: CGFloat, lift: CGFloat = 0) -> SCNNode {
    let pivot = SCNNode()
    let z = sqrt(max(1 - x * x - y * y, 0))
    pivot.eulerAngles = SCNVector3(-asin(y), atan2(x, z), 0)
    node.position = SCNVector3(0, 0, headR * 0.985 + lift)
    pivot.addChildNode(node)
    return pivot
}

let ink = material(rgb(0x0B1E5B), roughness: 0.25, clearcoat: 0.6)
for side in [-1.0, 1.0] as [CGFloat] {
    // 目（縦長の、少し盛り上がった粒）
    let eye = SCNNode(geometry: SCNSphere(radius: 0.085))
    eye.geometry?.firstMaterial = ink
    eye.scale = SCNVector3(0.78, 1.15, 0.38)
    character.addChildNode(onSurface(eye, x: side * 0.25, y: 0.02))
    // 目の照り
    let shine = SCNNode(geometry: SCNSphere(radius: 0.022))
    shine.geometry?.firstMaterial = material(.white, roughness: 0.1)
    shine.geometry?.firstMaterial?.emission.contents = NSColor.white
    character.addChildNode(onSurface(shine, x: side * 0.25 + 0.025, y: 0.07, lift: 0.03))
    // ほっぺ（薄く平たい、半透明の桃色）
    let cheek = SCNNode(geometry: SCNSphere(radius: 0.13))
    let cheekMat = material(rgb(0xFF7A9C), roughness: 0.9)
    cheekMat.transparency = 0.55
    cheek.geometry?.firstMaterial = cheekMat
    cheek.scale = SCNVector3(1, 0.6, 0.12)
    character.addChildNode(onSurface(cheek, x: side * 0.47, y: -0.17))
}
// 口（にっこりの弧を、細い管で）
do {
    let path = CGMutablePath()
    path.addArc(center: .zero, radius: 0.11, startAngle: .pi * 1.18, endAngle: .pi * 1.82, clockwise: false)
    let stroke = path.copy(strokingWithWidth: 0.036, lineCap: .round, lineJoin: .round, miterLimit: 1)
    let bezier = NSBezierPath(cgPath: stroke)
    bezier.flatness = 0.0005   // 細かく分けて、なめらかな弧にする
    let shape = SCNShape(path: bezier, extrusionDepth: 0.03)
    shape.firstMaterial = ink
    let mouth = SCNNode(geometry: shape)
    character.addChildNode(onSurface(mouth, x: 0, y: -0.04, lift: 0.005))
}

// MARK: ヘッドホン

let band = rgb(dark ? 0xFF5C86 : 0xF23D6E)
let bandShade = rgb(dark ? 0xC92E5C : 0xC21F50)
let cushion = rgb(dark ? 0xFFC2D3 : 0xFFB3C7)
let bandMat = material(band, roughness: 0.35, clearcoat: 0.8)
let shadeMat = material(bandShade, roughness: 0.6)
let cushionMat = material(cushion, roughness: 0.85)

/// 頭の上を通る弧の帯（正面から見た形を、前後に押し出す）
func arcBand(inner: CGFloat, outer: CGFloat, from: CGFloat, depth: CGFloat, chamfer: CGFloat) -> SCNShape {
    let p = NSBezierPath()
    p.appendArc(withCenter: .zero, radius: outer, startAngle: from, endAngle: 180 - from, clockwise: false)
    p.appendArc(withCenter: .zero, radius: inner, startAngle: 180 - from, endAngle: from, clockwise: true)
    p.close()
    p.flatness = 0.002
    let s = SCNShape(path: p, extrusionDepth: depth)
    s.chamferRadius = chamfer
    return s
}

// 外の帯
let bandNode = SCNNode(geometry: arcBand(inner: bandInner, outer: bandOuter, from: bandFrom, depth: bandDepth, chamfer: 0.06))
bandNode.geometry?.firstMaterial = bandMat
character.addChildNode(bandNode)
// 内側の当て布（頭に触れる側。少し細く、濃い色）
let pad = SCNNode(geometry: arcBand(inner: bandInner - 0.035, outer: bandInner + 0.02, from: bandFrom + 18, depth: bandDepth * 0.7, chamfer: 0.015))
pad.geometry?.firstMaterial = shadeMat
character.addChildNode(pad)

for side in [-1.0, 1.0] as [CGFloat] {
    // バンドの端から耳あてへのつなぎ（短い柱）
    let endX = (bandInner + bandOuter) / 2 * cos(bandFrom * .pi / 180) * side
    let endY = (bandInner + bandOuter) / 2 * sin(bandFrom * .pi / 180)
    let yoke = SCNNode(geometry: SCNCapsule(capRadius: 0.07, height: 0.32))
    yoke.geometry?.firstMaterial = shadeMat
    yoke.position = SCNVector3(endX, (endY + cupY + cupR * 0.4) / 2, 0)
    character.addChildNode(yoke)

    // 耳あての殻（横向きの、角の丸い円柱）
    let shell = SCNNode(geometry: SCNCylinder(radius: cupR, height: 0.26))
    (shell.geometry as! SCNCylinder).radialSegmentCount = 72
    shell.geometry?.firstMaterial = bandMat
    shell.eulerAngles = SCNVector3(0, 0, CGFloat.pi / 2)
    shell.position = SCNVector3(side * (cupX + 0.13), cupY, 0)
    character.addChildNode(shell)
    // 殻の外側のふくらみ（ふち）
    let rim = SCNNode(geometry: SCNTorus(ringRadius: cupR - 0.06, pipeRadius: 0.07))
    rim.geometry?.firstMaterial = bandMat
    rim.eulerAngles = SCNVector3(0, 0, CGFloat.pi / 2)
    rim.position = SCNVector3(side * (cupX + 0.26), cupY, 0)
    character.addChildNode(rim)
    // 外側のふた（少し明るい、平たい丸）
    let cap = SCNNode(geometry: SCNCylinder(radius: cupR - 0.1, height: 0.04))
    (cap.geometry as! SCNCylinder).radialSegmentCount = 72
    // 横を向いた面は光が当たりにくく、暗い穴に見えるので、少し自ら光らせる
    let capMat = material(band.blended(withFraction: 0.3, of: .white)!, roughness: 0.45)
    capMat.emission.contents = band.withAlphaComponent(0.35)
    cap.geometry?.firstMaterial = capMat
    cap.eulerAngles = SCNVector3(0, 0, CGFloat.pi / 2)
    cap.position = SCNVector3(side * (cupX + 0.27), cupY, 0)
    character.addChildNode(cap)
    // クッション（頭に当たる側。やわらかい桃色のドーナツ）
    let pillow = SCNNode(geometry: SCNTorus(ringRadius: cupR - 0.12, pipeRadius: 0.11))
    pillow.geometry?.firstMaterial = cushionMat
    pillow.eulerAngles = SCNVector3(0, 0, CGFloat.pi / 2)
    pillow.position = SCNVector3(side * (cupX - 0.04), cupY, 0)
    character.addChildNode(pillow)
}

// MARK: 場面（光・カメラ）

let scene = SCNScene()
scene.background.contents = dark ? rgb(0x0E1838) : rgb(0xE6F0FF)
scene.lightingEnvironment.contents = dark ? rgb(0x2E3F70) : rgb(0xDCEBFF)
scene.lightingEnvironment.intensity = 1.2
scene.rootNode.addChildNode(character)

func light(_ type: SCNLight.LightType, _ color: NSColor, _ intensity: CGFloat, at p: SCNVector3, shadows: Bool = false) {
    let l = SCNLight()
    l.type = type
    l.color = color
    l.intensity = intensity
    if shadows {
        l.castsShadow = true
        l.shadowRadius = 12
        l.shadowSampleCount = 16
        l.shadowMode = .deferred
        l.shadowColor = NSColor(white: 0, alpha: 0.3)
    }
    let n = SCNNode()
    n.light = l
    n.position = p
    n.look(at: SCNVector3(0, 0, 0))
    scene.rootNode.addChildNode(n)
}
light(.directional, .white, 1400, at: SCNVector3(-3, 4, 5), shadows: true)      // 左上前からの主な光
light(.directional, rgb(0xBFD8FF), 500, at: SCNVector3(4, 1, 3))                // 右からの青い補い
light(.directional, rgb(0xFFE7F0), 700, at: SCNVector3(0, 3, -5))               // 後ろからの縁の光
light(.ambient, rgb(0xC9DCFF), 250, at: SCNVector3(0, 0, 0))

let camera = SCNNode()
camera.camera = SCNCamera()
camera.camera?.fieldOfView = 24
camera.camera?.wantsHDR = true
camera.camera?.bloomIntensity = 0.1
scene.rootNode.addChildNode(camera)

// MARK: 描く

let views: [(String, CGFloat, CGFloat)] = [  // 名前・左右の向き（度）・見下ろす角度（度）
    ("正面", 0, 4), ("斜め", 35, 10), ("横", 85, 4), ("上から", -30, 35)
]
let tile = 640
let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
renderer.scene = scene
renderer.pointOfView = camera
var images: [(String, NSImage)] = []
for (name, yaw, pitch) in views {
    let distance: CGFloat = 8.4
    let yr = yaw * .pi / 180, pr = pitch * .pi / 180
    camera.position = SCNVector3(distance * sin(yr) * cos(pr), distance * sin(pr) + 0.1, distance * cos(yr) * cos(pr))
    camera.look(at: SCNVector3(0, 0.12, 0))
    let image = renderer.snapshot(atTime: 0, with: CGSize(width: tile, height: tile), antialiasingMode: .multisampling4X)
    images.append((name, image))
}

let sheet = NSImage(size: NSSize(width: tile * 2, height: tile * 2))
sheet.lockFocus()
for (i, (name, image)) in images.enumerated() {
    let x = (i % 2) * tile, y = (1 - i / 2) * tile
    image.draw(in: NSRect(x: x, y: y, width: tile, height: tile))
    (name as NSString).draw(at: NSPoint(x: x + 20, y: y + tile - 44), withAttributes: [
        .font: NSFont.systemFont(ofSize: 26, weight: .semibold),
        .foregroundColor: dark ? NSColor.white : NSColor(white: 0.25, alpha: 1)])
}
sheet.unlockFocus()
let rep = NSBitmapImageRep(data: sheet.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
