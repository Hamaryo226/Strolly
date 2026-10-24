import MapKit
import SoundWalkCore
import SwiftUI

/// 歩いた順にルートをたどり直す（記録の日の「ルートを再生」）。
/// 印がルートの上を進み、通った所は曲の色で描き、今の曲のジャケットと曲名を下に出す。
/// 曲と曲の間（歩かずに止まっていた・記録の切れ目）は飛ばし、聴いていた時間だけを1分ほどに縮めて見せる
struct RouteReplayView: View {
    let items: [ReplayItem]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var timeline: ReplayTimeline
    @State private var progress: Double = 0
    @State private var isPlaying = false
    @State private var speed: Double = 1
    @State private var position: MapCameraPosition = .automatic
    @State private var lastCameraMove = Date.distantPast
    /// 通り終えた曲の線（曲が変わったときだけ作り直す）
    @State private var walkedCache = WalkedChains()

    init(items: [ReplayItem]) {
        self.items = items
        _timeline = State(initialValue: ReplayTimeline(items: items))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            TimelineView(.animation(minimumInterval: 1 / 20, paused: !isPlaying)) { context in
                let now = timeline.state(at: progress)
                let current = timeline.legIndex(at: progress)
                let walked = walkedCache.chains(before: current, in: timeline)
                Map(position: $position, interactionModes: [.pan, .zoom]) {
                    // 全体は薄く、通り終えた所は濃く、今の曲は曲の色で（曲が多い日でも軽いよう、続いている曲の線はつないで1本にする）
                    ForEach(Array(timeline.backgroundChains.enumerated()), id: \.offset) { _, chain in
                        MapPolyline(coordinates: chain)
                            .stroke(.gray.opacity(0.35), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    }
                    ForEach(Array(walked.enumerated()), id: \.offset) { _, chain in
                        MapPolyline(coordinates: chain)
                            .stroke(Color.accentColor.opacity(0.85), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    }
                    if let leg = current.flatMap({ timeline.legs.indices.contains($0) ? timeline.legs[$0] : nil }) {
                        let partial = leg.coordinates(upTo: progress)
                        if partial.count >= 2 {
                            MapPolyline(coordinates: partial)
                                .stroke(leg.color, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                        }
                    }
                    if let point = now?.coordinate {
                        Annotation("", coordinate: point, anchor: .center) {
                            Circle()
                                .fill(now?.color ?? .accentColor)
                                .frame(width: 18, height: 18)
                                .overlay(Circle().stroke(.white, lineWidth: 3))
                                .shadow(radius: 3)
                        }
                    }
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .onChange(of: context.date) { advance(to: context.date) }
            }
            .ignoresSafeArea()

            controls
        }
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
            }
            .padding()
            .accessibilityLabel("閉じる")
        }
        .onAppear {
            position = .rect(timeline.boundingRect)
            if !reduceMotion { start() }
        }
    }

    // MARK: - 下の操作

    private var controls: some View {
        let now = timeline.state(at: progress)
        return VStack(spacing: 12) {
            if let play = now?.play {
                HStack(spacing: 12) {
                    Artwork(url: play.artworkURL, size: 52, cornerRadius: 6)
                        .id(play.playID)
                        .transition(.blurReplace)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(play.title).font(.headline).lineLimit(1)
                        Text(play.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let time = now?.time {
                        Text(TimeText.clock(time)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .animation(.snappy, value: play.playID)
            }
            Slider(value: Binding(get: { progress }, set: { value in
                progress = value
                lastTick = nil
            }), in: 0...1)
            HStack {
                Button { isPlaying ? pause() : start() } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 44, height: 44)
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel(isPlaying ? "一時停止" : "再生")
                Spacer()
                Picker("速さ", selection: $speed) {
                    Text("×1").tag(1.0)
                    Text("×2").tag(2.0)
                    Text("×4").tag(4.0)
                }
                .pickerStyle(.segmented)
                .frame(width: 160)
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - 進める

    @State private var lastTick: Date?

    private func start() {
        if progress >= 1 { progress = 0 }
        lastTick = nil
        isPlaying = true
    }

    private func pause() {
        isPlaying = false
        lastTick = nil
    }

    private func advance(to date: Date) {
        guard isPlaying else { return }
        defer { lastTick = date }
        guard let lastTick else { return }
        let step = date.timeIntervalSince(lastTick) / timeline.playbackSeconds * speed
        progress = min(1, progress + step)
        if progress >= 1 { pause() }
        // 地図は今の場所を追う（毎フレーム動かすと重いので、0.6秒ごと）
        if date.timeIntervalSince(lastCameraMove) > 0.6, let point = timeline.state(at: progress)?.coordinate {
            lastCameraMove = date
            withAnimation(.linear(duration: 0.6)) {
                position = .camera(MapCamera(centerCoordinate: point, distance: timeline.followDistance))
            }
        }
    }
}

/// たどり直す1曲（時刻順の点）
struct ReplayItem {
    let play: TrackPlayRecord
    let colorIndex: Int
    let points: [TimedCoordinate]
}

/// たどり直すための、曲ごとの区間を並べたもの。聴いていた時間だけをつなぎ、全体を 0〜1 の進み具合で表す
struct ReplayTimeline {
    struct Leg: Identifiable {
        let id: Int
        let play: TrackPlayRecord
        let color: Color
        let points: [TimedCoordinate]
        /// 点を減らした線（通り終えた所・全体を描く）
        let simplified: [CLLocationCoordinate2D]
        let startProgress: Double
        let endProgress: Double
        var coordinates: [CLLocationCoordinate2D] { points.map(\.coordinate.clCoordinate) }

        /// その進み具合までに通った所
        func coordinates(upTo progress: Double) -> [CLLocationCoordinate2D] {
            guard progress < endProgress else { return coordinates }
            guard let first = points.first, let last = points.last else { return [] }
            let t = first.timestamp.addingTimeInterval(
                (progress - startProgress) / max(endProgress - startProgress, 1e-9) * last.timestamp.timeIntervalSince(first.timestamp))
            var result = points.filter { $0.timestamp <= t }.map(\.coordinate.clCoordinate)
            if let p = PlayRoute.interpolate(points, at: t) { result.append(p.clCoordinate) }
            return result
        }
    }

    struct State {
        let play: TrackPlayRecord
        let coordinate: CLLocationCoordinate2D
        let color: Color
        let time: Date
    }

    let legs: [Leg]
    /// 全体の線（続いている曲どうしはつないだもの）
    let backgroundChains: [[CLLocationCoordinate2D]]
    /// 全体を見せる秒数（速さ×1のとき）。聴いていた時間によって 20〜75 秒
    let playbackSeconds: Double
    let boundingRect: MKMapRect
    /// 今の場所を追うときの地図の高さ（m）
    let followDistance: Double

    init(items: [ReplayItem]) {
        let pieces = items.filter { $0.points.count >= 2 }.map { ($0.play, $0.colorIndex, $0.points) }
        let durations = pieces.map { max($0.2.last!.timestamp.timeIntervalSince($0.2.first!.timestamp), 1) }
        let total = durations.reduce(0, +)
        var cursor = 0.0
        var legs: [Leg] = []
        for (k, piece) in pieces.enumerated() {
            let share = total > 0 ? durations[k] / total : 0
            let simplified = LineSimplifier.simplify(piece.2.map(\.coordinate), toleranceMeters: 4).map(\.clCoordinate)
            legs.append(Leg(id: k, play: piece.0, color: RoutePalette.color(at: piece.1), points: piece.2,
                            simplified: simplified, startProgress: cursor, endProgress: cursor + share))
            cursor += share
        }
        self.legs = legs
        backgroundChains = Self.chains(legs[...])
        playbackSeconds = min(max(total / 60, 20), 75)
        var rect = MKMapRect.null
        for leg in legs {
            for point in leg.points {
                let p = MKMapPoint(point.coordinate.clCoordinate)
                rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 1, height: 1))
            }
        }
        boundingRect = rect.isNull ? MKMapRect.world : rect.insetBy(dx: -rect.width * 0.15 - 500, dy: -rect.height * 0.25 - 500)
        // 歩いた範囲が広いほど高くから見る（900m〜4km）
        followDistance = min(max(max(rect.width, rect.height) / 3, 900), 4000)
    }

    /// 曲の線を、前の曲の終わりと次の曲の始まりが近ければ（80m以内）つないで、少ない本数にする
    static func chains(_ legs: ArraySlice<Leg>) -> [[CLLocationCoordinate2D]] {
        var chains: [[CLLocationCoordinate2D]] = []
        for leg in legs where leg.simplified.count >= 2 {
            if let last = chains.last?.last, let first = leg.simplified.first,
               CLLocation(latitude: last.latitude, longitude: last.longitude)
                .distance(from: CLLocation(latitude: first.latitude, longitude: first.longitude)) < 80 {
                chains[chains.count - 1].append(contentsOf: leg.simplified)
            } else {
                chains.append(leg.simplified)
            }
        }
        return chains
    }

    /// その進み具合で聴いている曲の番号
    func legIndex(at progress: Double) -> Int? {
        legs.firstIndex { progress <= $0.endProgress } ?? (legs.isEmpty ? nil : legs.count - 1)
    }

    func state(at progress: Double) -> State? {
        guard let leg = legs.first(where: { progress <= $0.endProgress }) ?? legs.last,
              let first = leg.points.first, let last = leg.points.last else { return nil }
        let fraction = min(max((progress - leg.startProgress) / max(leg.endProgress - leg.startProgress, 1e-9), 0), 1)
        let time = first.timestamp.addingTimeInterval(fraction * last.timestamp.timeIntervalSince(first.timestamp))
        guard let p = PlayRoute.interpolate(leg.points, at: time) else { return nil }
        return State(play: leg.play, coordinate: p.clCoordinate, color: leg.color, time: time)
    }
}

/// 通り終えた曲の線。曲が変わったときだけ作り直す（毎フレーム作ると、曲が多い日は重い）
final class WalkedChains {
    private var index: Int?
    private var cached: [[CLLocationCoordinate2D]] = []

    func chains(before index: Int?, in timeline: ReplayTimeline) -> [[CLLocationCoordinate2D]] {
        guard index != self.index else { return cached }
        self.index = index
        cached = index.map { ReplayTimeline.chains(timeline.legs[..<$0]) } ?? []
        return cached
    }
}
