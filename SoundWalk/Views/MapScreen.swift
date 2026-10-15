import MapKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// メイン画面。処理が終わった曲から順にルートが地図に現れる（半リアルタイム）。
/// 再生中の曲はルートを描かず、上部のバナーに「再生中」とだけ表示する。
struct MapScreen: View {
    @Environment(AppModel.self) private var model
    @AppStorage("crossfadeSeconds") private var crossfade: Double = 0

    @Query(filter: #Predicate<TrackPlayRecord> { $0.statusRaw == "processed" },
           sort: \TrackPlayRecord.observedAt)
    private var processedPlays: [TrackPlayRecord]

    @Query(sort: \RecordingSession.startedAt, order: .reverse)
    private var sessions: [RecordingSession]

    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var overlays: [PlayOverlay] = []
    @State private var selectedID: UUID?
    @State private var scrubMs: Double = 0
    @State private var cameraDistance: Double = 1000
    @State private var showAllSessions = false
    @State private var startBlocker: AppModel.StartBlocker?
    @State private var isStarting = false

    private var coordinator: RecordingCoordinator { model.coordinator }
    private var selected: PlayOverlay? { overlays.first { $0.id == selectedID } }

    var body: some View {
        MapReader { proxy in
            Map(position: $position, selection: $selectedID) {
                UserAnnotation()
                routeContent
                selectionContent
            }
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .onMapCameraChange { context in
                cameraDistance = context.camera.distance
            }
            .onTapGesture { point in
                if let coordinate = proxy.convert(point, from: .local) {
                    handleTap(at: GeoPoint(coordinate))
                }
            }
        }
        .safeAreaInset(edge: .top) { nowPlayingBanner }
        .safeAreaInset(edge: .bottom) {
            if selectedID == nil { recordButton }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Picker("表示", selection: $showAllSessions) {
                    Text("今回").tag(false)
                    Text("すべて").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 140)
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { HistoryView() } label: { Image(systemName: "list.bullet") }
            }
        }
        .sheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selectedID = nil } })) {
            if let selected {
                PlayDetailSheet(overlay: selected, scrubMs: $scrubMs)
                    .presentationDetents([.height(230)])
                    .presentationBackgroundInteraction(.enabled(upThrough: .height(230)))
                    .presentationDragIndicator(.visible)
            }
        }
        .onChange(of: overlayKey, initial: true) { rebuildOverlays() }
        .onChange(of: selectedID) { _, newValue in
            scrubMs = 0
            guard let overlay = overlays.first(where: { $0.id == newValue }),
                  let camera = overlay.route.cameraPosition() else { return }
            withAnimation(.easeInOut) { position = camera }
        }
        .alert(blockerTitle, isPresented: Binding(get: { startBlocker != nil }, set: { if !$0 { startBlocker = nil } })) {
            if startBlocker != .permissionPending && startBlocker != .locationRestricted {
                Button("設定を開く") { model.locationPermission.openSettings() }
            }
            Button("閉じる", role: .cancel) {}
        } message: {
            Text(blockerMessage)
        }
    }

    // MARK: - 記録を始められないとき

    private var blockerTitle: String {
        switch startBlocker {
        case .reducedAccuracy?: return "正確な位置情報が必要です"
        case .permissionPending?: return "位置情報の確認に答えてください"
        default: return "位置情報が使えません"
        }
    }

    private var blockerMessage: String {
        switch startBlocker {
        case .locationDenied?:
            return "設定 > SoundWalk > 位置情報 で「このAppの使用中」を選んでください。"
        case .locationRestricted?:
            return "スクリーンタイムなどの制限で、このiPhoneでは位置情報を使えません。"
        case .reducedAccuracy?:
            return "曲ごとのルートを記録するには、正確な位置情報が必要です。設定 > SoundWalk > 位置情報 で「正確な位置情報」をオンにしてください。"
        case .permissionPending?:
            return "確認に答えてから、もう一度「記録を開始」を押してください。"
        case nil:
            return ""
        }
    }

    // MARK: - マップの中身

    @MapContentBuilder
    private var routeContent: some MapContent {
        ForEach(overlays) { overlay in
            let isSelected = overlay.id == selectedID
            let isDimmed = selectedID != nil && !isSelected
            ForEach(Array(overlay.route.polylines.enumerated()), id: \.offset) { _, line in
                MapPolyline(coordinates: line.map(\.clCoordinate))
                    .stroke(overlay.color.opacity(isDimmed ? 0.3 : 1),
                            style: StrokeStyle(lineWidth: isSelected ? 7 : 4, lineCap: .round, lineJoin: .round))
            }
            if let start = overlay.route.startPoint {
                Annotation(overlay.title, coordinate: start.clCoordinate, anchor: .center) {
                    StartBadge(color: overlay.color, isSelected: isSelected)
                        .opacity(isDimmed ? 0.4 : 1)
                }
                .annotationTitles(isSelected ? .visible : .hidden)
                .tag(overlay.id)
            }
        }
    }

    @MapContentBuilder
    private var selectionContent: some MapContent {
        if let selected {
            ForEach(Array(selected.route.pausePoints.enumerated()), id: \.offset) { _, point in
                Annotation("一時停止", coordinate: point.clCoordinate, anchor: .center) {
                    Image(systemName: "pause.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white, selected.color)
                }
                .annotationTitles(.hidden)
            }
            if let pin = selected.route.coordinate(atSongMs: Int(scrubMs)) {
                Annotation(TimeText.songPosition(Int(scrubMs)), coordinate: pin.clCoordinate, anchor: .bottom) {
                    ScrubPin(color: selected.color)
                }
            }
        }
    }

    // MARK: - オーバーレイ

    /// 表示対象か、道沿い補正でルートが変わったときだけデコードし直す
    private struct OverlayKey: Equatable {
        var ids: [UUID]
        var versions: [Date?]
        var showAll: Bool
    }

    private var latestSessionID: UUID? { sessions.first?.id }

    private var visiblePlays: [TrackPlayRecord] {
        showAllSessions ? processedPlays : processedPlays.filter { $0.session?.id == latestSessionID }
    }

    private var overlayKey: OverlayKey {
        OverlayKey(ids: visiblePlays.map(\.playID), versions: visiblePlays.map(\.roadMatchedAt),
                   showAll: showAllSessions)
    }

    private func rebuildOverlays() {
        overlays = visiblePlays.enumerated().compactMap { index, record in
            PlayOverlay(record: record, color: RoutePalette.color(at: index))
        }
        if let selectedID, !overlays.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
    }

    // MARK: - タップ

    /// ルートの近くをタップしたらその曲を選択。選択中の曲のルートならシークバーをその地点に合わせる
    private func handleTap(at coordinate: GeoPoint) {
        // 画面上でおよそ指1本分（ズームに応じて変える）
        let threshold = max(15, cameraDistance * 0.04)

        if let selected, let hit = selected.route.nearest(to: coordinate), hit.distanceMeters <= threshold {
            withAnimation(.snappy) { scrubMs = Double(hit.songMs) }
            return
        }
        let hits = overlays.compactMap { overlay -> (UUID, Int, Double)? in
            guard let hit = overlay.route.nearest(to: coordinate), hit.distanceMeters <= threshold else { return nil }
            return (overlay.id, hit.songMs, hit.distanceMeters)
        }
        if let best = hits.min(by: { $0.2 < $1.2 }) {
            selectedID = best.0
            // onChange(selectedID) で 0 に戻るので次のフレームで合わせる
            DispatchQueue.main.async { scrubMs = Double(best.1) }
        } else {
            selectedID = nil
        }
    }

    // MARK: - オーバーレイUI

    @ViewBuilder
    private var nowPlayingBanner: some View {
        if coordinator.isRecording {
            HStack(spacing: 10) {
                if let now = coordinator.nowPlaying {
                    Image(systemName: now.isPlaying ? "waveform" : "pause.fill")
                        .symbolEffect(.variableColor.iterative, isActive: now.isPlaying)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(now.isPlaying ? "再生中" : "一時停止中")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text("\(now.track.title) — \(now.track.artist)")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    SpotifyMark(size: 21)
                } else {
                    Image(systemName: "music.note")
                    Text("再生を待っています…").font(.subheadline)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16)
        }
        if let error = coordinator.lastError {
            Text(error)
                .font(.footnote)
                .padding(10)
                .background(.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 16)
        }
    }

    private var recordButton: some View {
        Button {
            if coordinator.isRecording {
                coordinator.stop()
            } else {
                isStarting = true
                Task {
                    startBlocker = await model.startRecording(crossfade: crossfade)
                    if startBlocker == nil { showAllSessions = false }
                    isStarting = false
                }
            }
        } label: {
            Label(coordinator.isRecording ? "記録を終了" : "記録を開始",
                  systemImage: coordinator.isRecording ? "stop.fill" : "record.circle")
                .font(.headline)
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .tint(coordinator.isRecording ? Color.red : Color.accentColor)
        .disabled(isStarting)
        .clipShape(Capsule())
        .padding(.bottom, 8)
    }
}

private struct StartBadge: View {
    let color: Color
    let isSelected: Bool

    var body: some View {
        Image(systemName: "music.note")
            .font(.system(size: isSelected ? 14 : 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: isSelected ? 28 : 20, height: isSelected ? 28 : 20)
            .background(color, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .shadow(radius: 2)
    }
}

private struct ScrubPin: View {
    let color: Color

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "headphones")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(color, in: Circle())
                .overlay(Circle().stroke(.white, lineWidth: 2.5))
            Triangle()
                .fill(color)
                .frame(width: 10, height: 7)
        }
        .shadow(radius: 3)
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}
