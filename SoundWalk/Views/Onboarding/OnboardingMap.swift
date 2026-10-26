import MapKit
import SwiftUI

/// イントロの4枚で共通の1枚の地図。ページを移っても地図は置いたままで、カメラだけが動き、1本のルートが続いて伸びていく。
/// ルート・印・ジャケットは地図の上に SwiftUI で描く（地図の座標を画面の位置に直して描く。
/// MapKit の線を毎フレーム作り直すより軽く、描き進める動きをなめらかにできる）。
/// 触れない（イントロの絵として見せるだけ）。読み上げでは飛ばす（同じことを見出しと説明で伝える）
struct OnboardingMap: View {
    let scene: OnboardingScene
    /// 今の場面が始まった時刻
    let sceneStart: Date
    /// 地図の上で文字が重なる高さ（ポイント）。道はこの下の空いている所に収める
    var topInset: CGFloat = 0
    /// 地図の下の端の「マップ」と「法律に基づく情報」の表記の分の高さ（いつも同じにする。
    /// 変えると MapKit の距離と映る大きさの関係が変わり、収め直しが合わなくなる）
    private static let legalHeight: CGFloat = 30
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: MapCameraPosition = .rect(OnboardingScene.intro.mapRect)
    /// カメラが動くたびに増やし、上に描くルートを地図に合わせて描き直す
    @State private var cameraTick = 0
    @State private var size: CGSize = .zero
    /// 直し続けている回数（収まらないときに直し続けないように）
    @State private var corrections = 0

    var body: some View {
        MapReader { proxy in
            Map(position: $position, interactionModes: []) {}
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
                .mapControls {}
                .safeAreaPadding(.bottom, Self.legalHeight)
                .onMapCameraChange(frequency: .continuous) { cameraTick &+= 1 }
                .onMapCameraChange(frequency: .onEnd) { context in
                    correct(camera: context.camera, proxy: proxy)
                }
                .overlay {
                    // 地図を少し背景の色に寄せ、ルートと曲の色を主役にする
                    Color(uiColor: .systemBackground).opacity(0.35)
                }
                .overlay {
                    // 地図の座標を画面全体の位置に直し、この面の位置を引く（地図の安全領域をずらしているので、
                    // 地図の「local」はこの面と食い違う）
                    // 地図は北が上で傾けないので、座標から画面の位置へは1次の式で直せる。
                    // 毎フレーム MapKit に尋ねるのは3点だけにし、ルートの点はその式で直す（全部尋ねると重くて描けなくなる）
                    GeometryReader { geometry in
                        let origin = geometry.frame(in: .global).origin
                        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
                            let frame = scene.frame(at: timeline.date.timeIntervalSince(sceneStart), reduceMotion: reduceMotion)
                            if let projection = MapProjection(proxy: proxy, origin: origin) {
                                OnboardingRouteOverlay(frame: frame, project: projection.point(for:), tick: cameraTick)
                            }
                        }
                    }
                    .allowsHitTesting(false)
                }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onChange(of: scene) { _, _ in fit(animated: true) }
        // 文字の大きさなどで、地図の空いている所が変わったら収め直す
        .onChange(of: topInset) { _, _ in fit(animated: true) }
        .onChange(of: size) { _, _ in fit(animated: true) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 道を、文字のない所（上の文字の下から、地図の下の表記の上まで）いっぱいに収める。
    /// まず MapKit に範囲で収めてもらい、止まったら道が実際に画面のどこにどの大きさで映ったかを測って、
    /// カメラの距離と中心を直す（`correct`。MapKit に範囲で収めてもらうと、余白が大きくつく）
    private func fit(animated: Bool) {
        corrections = 0
        withAnimation(animated && !reduceMotion ? .smooth(duration: 1.1) : nil) { position = .rect(scene.mapRect) }
    }

    private func correct(camera: MapCamera, proxy: MapProxy) {
        let rect = scene.mapRect
        guard size.width > 0, rect.width > 0, corrections < 4,
              let a = proxy.convert(MKMapPoint(x: rect.minX, y: rect.minY).coordinate, to: .local),
              let b = proxy.convert(MKMapPoint(x: rect.maxX, y: rect.maxY).coordinate, to: .local),
              b.x - a.x > 1 else { return }
        let scale = (b.x - a.x) / rect.width
        let visibleHeight = max(size.height - topInset - Self.legalHeight, 80)
        let padding = scene.mapPadding
        let wanted = min(size.width / (rect.width * padding), visibleHeight / (rect.height * padding))
        let center = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let wantedCenter = CGPoint(x: size.width / 2, y: topInset + visibleHeight / 2)
        let offset = CGPoint(x: center.x - wantedCenter.x, y: center.y - wantedCenter.y)
        guard abs(scale / wanted - 1) > 0.03 || hypot(offset.x, offset.y) > 4 else { return }
        corrections += 1
        // 道の中心を、空いている所の真ん中へ動かす（画面の位置の差を、地図の上の差に直す）
        let now = MKMapPoint(camera.centerCoordinate)
        let moved = MKMapPoint(x: now.x + Double(offset.x / scale), y: now.y + Double(offset.y / scale))
        let fixed = MapCamera(centerCoordinate: moved.coordinate, distance: camera.distance * scale / wanted)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { position = .camera(fixed) }
    }
}

/// 座標から画面の位置への1次の式（ルートの真ん中あたりの3点から作る。数kmの範囲ならずれは1pt未満）
private struct MapProjection {
    let base: CLLocationCoordinate2D
    let basePoint: CGPoint
    let perLatitude: CGPoint
    let perLongitude: CGPoint

    init?(proxy: MapProxy, origin: CGPoint) {
        let base = OnboardingWalk.coordinate(at: OnboardingWalk.length / 2)
        let step = 0.01
        func project(_ c: CLLocationCoordinate2D) -> CGPoint? {
            proxy.convert(c, to: .global).map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
        }
        guard let p0 = project(base),
              let pLat = project(CLLocationCoordinate2D(latitude: base.latitude + step, longitude: base.longitude)),
              let pLon = project(CLLocationCoordinate2D(latitude: base.latitude, longitude: base.longitude + step))
        else { return nil }
        self.base = base
        basePoint = p0
        perLatitude = CGPoint(x: (pLat.x - p0.x) / step, y: (pLat.y - p0.y) / step)
        perLongitude = CGPoint(x: (pLon.x - p0.x) / step, y: (pLon.y - p0.y) / step)
    }

    func point(for c: CLLocationCoordinate2D) -> CGPoint? {
        let dLat = c.latitude - base.latitude, dLon = c.longitude - base.longitude
        return CGPoint(x: basePoint.x + perLatitude.x * dLat + perLongitude.x * dLon,
                       y: basePoint.y + perLatitude.y * dLat + perLongitude.y * dLon)
    }
}

/// 地図の上に描くルート・GPS の点・曲の始まりの印・再生位置・ジャケット
private struct OnboardingRouteOverlay: View {
    let frame: OnboardingRouteFrame
    let project: (CLLocationCoordinate2D) -> CGPoint?
    /// カメラが動いたら描き直す（中身では使わない）
    let tick: Int
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Canvas { context, _ in
                drawRawFixes(in: &context)
                drawRoute(in: &context)
                drawPlayhead(in: &context)
            }
            if frame.showsArtwork {
                artworkPins
            }
        }
    }

    /// 線の下に敷く縁（地図の上でも線が埋もれないように）
    private var casing: Color { colorScheme == .dark ? .black : .white }

    private func path(from: Double, to: Double) -> Path? {
        let points = OnboardingWalk.points(from: from, to: to).compactMap(project)
        guard points.count >= 2 else { return nil }
        var path = Path()
        path.addLines(points)
        return path
    }

    private func drawRoute(in context: inout GraphicsContext) {
        let style = StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
        let casingStyle = StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round)
        let songs = OnboardingWalk.songs.filter { $0.start < frame.drawn }
        // 縁を先に全部描き、曲の線どうしの継ぎ目に縁が重ならないようにする
        for song in songs {
            if let path = path(from: song.start, to: min(song.end, frame.drawn)) {
                context.stroke(path, with: .color(casing.opacity(0.9)), style: casingStyle)
            }
        }
        for song in songs {
            if let path = path(from: song.start, to: min(song.end, frame.drawn)) {
                context.stroke(path, with: .color(song.color), style: style)
            }
        }
        // 曲が変わった所に小さな印
        for song in songs.dropFirst() {
            guard let p = project(OnboardingWalk.coordinate(at: song.start)) else { continue }
            let dot = Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8))
            context.fill(dot, with: .color(casing))
            context.stroke(dot, with: .color(song.color), lineWidth: 2)
        }
    }

    /// 補正する前の GPS の点。ルートが通ったあとも薄く残し、補正したルートが揺れた点の中を通っていることが分かるようにする
    private func drawRawFixes(in context: inout GraphicsContext) {
        guard frame.rawTo > frame.rawFrom else { return }
        for fix in OnboardingWalk.rawFixes where fix.meters >= frame.rawFrom && fix.meters <= frame.rawTo {
            guard let p = project(fix.coordinate) else { continue }
            let behind = frame.drawn - fix.meters
            let opacity = behind <= 0 ? 0.85 : max(0.45, 0.85 - behind / 400)
            let dot = Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
            context.fill(dot, with: .color(.gray.opacity(opacity)))
        }
    }

    private func drawPlayhead(in context: inout GraphicsContext) {
        guard let meters = frame.playhead, let p = project(OnboardingWalk.coordinate(at: meters)) else { return }
        let color = frame.current.map { OnboardingWalk.songs[$0].color } ?? .accentColor
        // 広がって消える波紋
        let radius = 8 + 14 * frame.pulse
        context.fill(Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)),
                     with: .color(color.opacity(0.35 * (1 - frame.pulse))))
        let dot = Path(ellipseIn: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
        context.fill(dot, with: .color(.white))
        context.stroke(dot, with: .color(color), lineWidth: 4)
    }

    /// 2枚目: 曲を聴き始めた所に、その曲のジャケット。今の曲は少し大きく
    private var artworkPins: some View {
        ForEach(OnboardingWalk.songs.prefix(3)) { song in
            if let p = project(OnboardingWalk.coordinate(at: song.start)) {
                let isCurrent = song.id == frame.current
                OnboardingArtwork(song: song, size: 34)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(.white, lineWidth: 2)
                    }
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
                    .scaleEffect(isCurrent ? 1.18 : 1, anchor: .bottom)
                    .animation(.spring(duration: 0.4, bounce: 0.3), value: isCurrent)
                    .position(x: p.x, y: p.y - 26)
            }
        }
    }
}

/// 架空の曲のジャケット。曲の色の面に、小さな音符を1つ
struct OnboardingArtwork: View {
    let song: OnboardingWalk.Song
    var size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
            .fill(song.color)
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .frame(width: size, height: size)
    }
}
