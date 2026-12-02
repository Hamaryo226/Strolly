import MapKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// 歩いた順にルートをたどり直す（記録の日の「ルートを再生」）。
/// 印がルートの上を進み、通った所は曲の色で描き、今の曲のジャケットと曲名を下に出す。
/// 曲と曲の間（歩かずに止まっていた・記録の切れ目）は飛ばし、聴いていた時間だけを1分ほどに縮めて見せる
struct RouteReplayView: View {
    let day: Date
    let record: DayRecordSnapshot

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var timeline: ReplayTimeline?
    @State private var finishedLoading = false

    var body: some View {
        Group {
            if let timeline {
                RouteReplayContent(timeline: timeline)
            } else if finishedLoading {
                ContentUnavailableView("ルートを読み込めません", systemImage: "map")
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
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
        .task {
            let container = context.container
            let deletions = RecordChanges.shared.deletions
            let record = record
            let day = day
            let worker = Task.detached(priority: .userInitiated) {
                let items = try record.replayItems(day: day, in: ModelContext(container))
                return try ReplayTimeline(items: items)
            }
            let result = await withTaskCancellationHandler { try? await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            if deletions == RecordChanges.shared.deletions, let result, !result.legs.isEmpty {
                timeline = result
            }
            finishedLoading = true
        }
    }
}

private struct RouteReplayContent: View {
    let timeline: ReplayTimeline

    @Environment(\.reducesMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var progress: Double = 0
    @State private var isPlaying = false
    @State private var speed: Double = 1
    @State private var position: MapCameraPosition = .automatic
    @State private var clock = ReplayPlaybackClock()
    @State private var lastCameraMove: ContinuousClock.Instant?
    /// 通り終えた曲の線（曲が変わったときだけ作り直す）
    @State private var walkedCache = WalkedChains()
    @State private var activeStroke = ReplayActiveStroke()

    var body: some View {
        let now = timeline.state(at: progress)
        ZStack(alignment: .bottom) {
            replayMap(now).ignoresSafeArea()
            controls(now)
        }
        .background {
            // 時刻の通知と地図を分け、再生位置が進んだ時点で線を更新する。
            TimelineView(.animation(minimumInterval: 1 / 20, paused: !isPlaying || scenePhase != .active)) { context in
                Color.clear.onChange(of: context.date) { advance() }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onAppear {
            position = .rect(timeline.boundingRect)
            if !reduceMotion { start() }
        }
        .onChange(of: scenePhase) {
            clock.reset()
            lastCameraMove = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            clock.reset()
        }
    }

    private func replayMap(_ now: ReplayTimeline.State?) -> some View {
        let walked = walkedCache.prefix(before: now?.legIndex, in: timeline.routeChains)
        return Map(position: $position, interactionModes: [.pan, .zoom]) {
            // 全体は薄く、通り終えた所は濃く、今の曲は曲の色で描く。
            ForEach(timeline.routeChains.background.indices, id: \.self) { index in
                timeline.routeChains.background[index].content
                    .stroke(.gray.opacity(0.35), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            ForEach(walked.indices, id: \.self) { index in
                walked[index].content
                    .stroke(Color.accentColor.opacity(0.85), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            if let now {
                let leg = timeline.legs[now.legIndex]
                let active = activeStroke.frame(leg: now.legIndex, points: leg.points, at: now.time,
                                                endingAt: now.coordinate, isComplete: progress >= leg.endProgress,
                                                canSplit: leg.canSplitStroke)
                ForEach(active.completed.indices, id: \.self) { index in
                    MapPolyline(active.completed[index])
                        .stroke(leg.color, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                }
                if let line = active.tail {
                    MapPolyline(line)
                        .stroke(leg.color, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                }
                Annotation("", coordinate: now.coordinate, anchor: .center) {
                    Circle()
                        .fill(leg.color)
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(.white, lineWidth: 3))
                        .shadow(radius: 3)
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
    }

    // MARK: - 下の操作

    private func controls(_ now: ReplayTimeline.State?) -> some View {
        VStack(spacing: 12) {
            if let now {
                let play = timeline.legs[now.legIndex].play
                HStack(spacing: 12) {
                    Artwork(url: play.artworkURL, size: 52, cornerRadius: 6)
                        .id(play.playID)
                        .transition(.blurReplace)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(play.title).font(.headline).lineLimit(1)
                        Text(play.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(TimeText.clock(now.time)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                .animation(.snappy, value: play.playID)
            }
            Slider(value: Binding(get: { progress }, set: { value in
                progress = value
                clock.reset()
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

    private func start() {
        if progress >= 1 { progress = 0 }
        clock.reset()
        isPlaying = true
    }

    private func pause() {
        isPlaying = false
        clock.reset()
    }

    private func advance() {
        guard isPlaying, scenePhase == .active else { return }
        let tick = ContinuousClock.now
        guard let elapsed = clock.elapsed(at: tick) else { return }
        let step = elapsed / timeline.playbackSeconds * speed
        progress = min(1, progress + step)
        if progress >= 1 { pause() }
        // 地図は今の場所を追う（毎フレーム動かすと重いので、0.6秒ごと）
        if lastCameraMove.map({ $0.duration(to: tick) > .milliseconds(600) }) ?? true,
           let point = timeline.state(at: progress)?.coordinate {
            lastCameraMove = tick
            withAnimation(.linear(duration: 0.6)) {
                position = .camera(MapCamera(centerCoordinate: point, distance: timeline.followDistance))
            }
        }
    }
}

/// たどり直すための、曲ごとの区間を並べたもの。聴いていた時間だけをつなぎ、全体を 0〜1 の進み具合で表す
struct ReplayTimeline: Sendable {
    struct Leg: Identifiable, Sendable {
        let id: Int
        let play: DayRecordPlay
        let color: Color
        let points: [TimedCoordinate]
        let canSplitStroke: Bool
        let startProgress: Double
        let endProgress: Double
    }

    struct State {
        let legIndex: Int
        let coordinate: CLLocationCoordinate2D
        let time: Date
    }

    let legs: [Leg]
    let routeChains: ReplayRouteChains
    /// 全体を見せる秒数（速さ×1のとき）。聴いていた時間によって 20〜75 秒
    let playbackSeconds: Double
    let boundingRect: MKMapRect
    /// 今の場所を追うときの地図の高さ（m）
    let followDistance: Double

    init(items: [ReplayItem]) throws {
        try Task.checkCancellation()
        let pieces = items.filter { $0.points.count >= 2 }.map { ($0.play, $0.colorIndex, $0.points) }
        let durations = pieces.map { max($0.2.last!.timestamp.timeIntervalSince($0.2.first!.timestamp), 1) }
        let total = durations.reduce(0, +)
        var cursor = 0.0
        var legs: [Leg] = []
        var simplifiedPaths: [[CLLocationCoordinate2D]] = []
        legs.reserveCapacity(pieces.count)
        simplifiedPaths.reserveCapacity(pieces.count)
        var rect = MKMapRect.null
        for (k, piece) in pieces.enumerated() {
            try Task.checkCancellation()
            let share = total > 0 ? durations[k] / total : 0
            let coordinates = piece.2.map(\.coordinate)
            let simplified = try LineSimplifier.simplify(coordinates, toleranceMeters: 4) {
                try Task.checkCancellation()
            }
            simplifiedPaths.append(simplified.map(\.clCoordinate))
            let legRect = RouteMapBounds.covering([coordinates]) ?? .null
            try Task.checkCancellation()
            rect = rect.union(legRect)
            // 日付変更線を渡る線は、全体を MapKit に渡して同じ折り返しを使う。
            legs.append(Leg(id: k, play: piece.0, color: RoutePalette.color(at: piece.1), points: piece.2,
                            canSplitStroke: legRect.width < MKMapRect.world.width / 2,
                            startProgress: cursor, endProgress: cursor + share))
            cursor += share
        }
        self.legs = legs
        routeChains = try ReplayRouteChains(simplifiedPaths)
        playbackSeconds = min(max(total / 60, 20), 75)
        boundingRect = rect.isNull ? MKMapRect.world : rect.insetBy(dx: -rect.width * 0.15 - 500, dy: -rect.height * 0.25 - 500)
        // 歩いた範囲が広いほど高くから見る（900m〜4km）
        followDistance = min(max(max(rect.width, rect.height) / 3, 900), 4000)
    }

    /// その進み具合で聴いている曲の番号
    private func legIndex(at progress: Double) -> Int? {
        guard !legs.isEmpty else { return nil }
        var lower = 0
        var upper = legs.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if progress <= legs[middle].endProgress { upper = middle }
            else { lower = middle + 1 }
        }
        return min(lower, legs.count - 1)
    }

    func state(at progress: Double) -> State? {
        guard let index = legIndex(at: progress) else { return nil }
        let leg = legs[index]
        guard let first = leg.points.first, let last = leg.points.last else { return nil }
        let fraction = min(max((progress - leg.startProgress) / max(leg.endProgress - leg.startProgress, 1e-9), 0), 1)
        let time = first.timestamp.addingTimeInterval(fraction * last.timestamp.timeIntervalSince(first.timestamp))
        guard let p = PlayRoute.interpolate(leg.points, at: time) else { return nil }
        return State(legIndex: index, coordinate: p.clCoordinate, time: time)
    }
}

/// 途中まで通った線の形状は、同じ曲を再生している間も使い続ける。
@MainActor
private final class WalkedChains {
    private var index: Int?
    private var cached = ReplayRouteChains.Prefix(complete: [], partial: nil)

    func prefix(before index: Int?, in chains: ReplayRouteChains) -> ReplayRouteChains.Prefix {
        guard index != self.index else { return cached }
        self.index = index
        cached = chains.walked(before: index)
        return cached
    }
}
