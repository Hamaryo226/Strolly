import MapKit
import Observation
import SoundWalkCore
import SwiftData
import SwiftUI

/// メイン画面。処理が終わった曲から順にルートが地図に現れる（半リアルタイム）。
/// 再生中の曲はルートを描かず、上部のバナーに「再生中」とだけ表示する。
/// 常時記録なので記録ボタンはない。記録を始められないときと、許可の案内があるときだけ下部にカードを出す。
/// 曲ごとのジャケットの吹き出しは、画面上で重なったら1つにまとめて曲数を出す。
struct MapScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// 横向き（高さが詰まっている）。シートの代わりに左に浮かべるパネルで曲を出し、再生中のバーも左に寄せる
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// 広い画面（iPhone Duo を開いたとき・iPad）。縦でも横でも、シートの代わりに左のパネルを使う
    /// （広い画面ではシートが真ん中に浮かぶ形になり、地図を隠してしまう）
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// 横に送るページ（`AppPager`）の中で、今このページが出ているか。隠れたら選んでいる曲のシートを閉じる
    @Environment(\.isAppPageActive) private var isPageActive
    @Environment(\.isExpandedPlayerPresented) private var isExpandedPlayerPresented
    /// 再生中の曲のバーからプレイヤーを広げて出す（タブバーのあるとき）
    @Environment(\.playerZoomNamespace) private var playerZoom
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
    @Environment(\.appNavigation) private var navigation

    @Environment(\.modelContext) private var modelContext
    /// 記録し終えた曲（古い順）。`@Query` だと歩いている間の保存のたびに全部を読み直して重いので、
    /// 開いたときと、記録が変わったとき（`RecordChanges`）だけ読む
    @State private var loadedHistory: MapHistorySnapshot?
    @State private var loadedRecordVersion: Int?
    @State private var loadedHistoryRequest: HistoryLoadRequest?
    /// 読んだときの、記録を消した回数（`RecordChanges.deletions`）
    @State private var loadedDeletions = 0
    /// 記録がある日と、その日の曲数（新しい順。読んだときに数えておく）
    @State private var recordedDayCounts: [(day: Date, count: Int)] = []

    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var isMapVisible = false
    @State private var overlays: [PlayOverlay] = []
    @State private var overlaysByID: [UUID: PlayOverlay] = [:]
    @State private var annotationPoints: [MapAnnotationPoint] = []
    @State private var annotationIndex: MapAnnotationIndex?
    @State private var routeLines = MapRouteLineLayer()
    @State private var requestedRouteID: UUID?
    @State private var selectedRoute: SelectedRoute?
    @State private var scrub = RouteScrubState()
    /// 今のカメラの高さ（タップの当たり判定の幅に使う）。地図を動かすたびに変わるが、画面の描き直しは要らないので
    /// 見張られない入れ物に入れる（@State にすると、動かしている間ずっと画面全体を描き直して重くなる）
    @State private var camera = CameraBox()
    /// デコードしたルートの置き場（曲の番号ごと。道沿い補正でルートが変わったものだけデコードし直す）
    @State private var routeCache = MapRouteCache()
    @State private var displayedOverlayKey: OverlayKey?
    @State private var displayedOverlayRecords: [MapPlayRecord] = []
    @State private var showAllDays = false
    /// 「すべて」で、曲を聴いた所の濃淡を出す（`ListeningHeatmap`）。出している間は曲のルートと吹き出しを隠す
    @State private var showsHeatmap = false
    @State private var heatmap: HeatmapSnapshot?
    /// 記録閲覧モード（日付と時間帯を選んで、その間の記録だけを見る）
    @State private var isBrowsing = false
    @State private var selectsLatestBrowseDayWhenReady = false
    /// 記録閲覧モードで見る日と時間帯
    @State private var browseDay = Calendar.current.startOfDay(for: Date())
    @State private var halfDay: HalfDay = .allDay
    /// 記録閲覧モードを始める前の地図の見え方（終えたら戻す）
    @State private var cameraBeforeBrowsing: MapCamera?
    /// 見えている曲に地図を合わせる予約（続けて変えたときは最後の1回だけ動かす）
    @State private var fitTask: Task<Void, Never>?
    /// 上の帯を出し入れした時刻（出し入れの途中で地図を合わせないように待つ）
    @State private var browseBarChangedAt = Date.distantPast
    /// 記録閲覧モードの帯を小さくまとめているか（地図を指で動かすとまとめ、タップで元に戻す）
    @State private var isBrowseBarMinimized = false
    /// 記録閲覧モードの帯の高さと、地図の見えている高さ（帯で隠れる分を空けて、曲のルートを地図に合わせる）
    @State private var browseBarHeight: CGFloat = 0
    @State private var mapVisibleHeight: CGFloat = 0
    /// プレイヤーから移った、アルバム・アーティストのページ
    @Remembered("route") private var musicRoute: MusicRoute? = nil
    /// 再生中のバーをタップしたときのプレイヤー
    @State private var showsPlayer = false
    /// プレイヤーを開いている（開こうとしている）間。プレイヤーは縦に固定するので、横向きで曲を選んだまま開くと
    /// 地図も縦に回る。その間に縦向きのシートが出てプレイヤーとぶつからないよう、シートを出さない
    @State private var isPlayerUp = false
    /// プレイヤーが実際に画面に出ている間（出す・閉じる途中で止まったままになっていないかを確かめる）
    @State private var isPlayerOnScreen = false
    /// 向きを変えている最中。回り終わってから縦向きのシートを出す（回っている途中で出すと、位置と高さがずれる）
    @State private var isRotating = false
    /// 詳細シートを閉じ終わったらプレイヤーを開く（シートは同時に2つ出せないため）
    @State private var opensPlayerAfterDismiss = false
    @GestureState private var isPinching = false
    @State private var annotations = RouteAnnotationState()
    /// まとまりをタップしたときに、下のシートで一覧にする曲
    @State private var clusterIDs: [UUID]?
    /// 地図を長押しした辺りで聴いた曲（全部の日から）
    @State private var nearby: NearbySongs?
    @State private var nearbyRequest: NearbySearchRequest?
    /// シートの中身の高さ（余白が出ないよう中身に合わせる）。出す前に見えないところで測っておく
    @State private var sheetHeight: CGFloat = 200
    /// 実際に出たシートの中身の幅。測る幅をこれにそろえる（iOS のバージョンでシートの左右の余白が違う）
    @State private var sheetActualWidth: CGFloat?
    /// 向きの切り替えの回数。続けて回したとき、古い切り替えの待ちを捨てる
    @State private var rotationCount = 0
    /// シートに出している中身。閉じるアニメーションの間も中身が消えないよう、閉じ終わるまで残す
    @State private var shownRoute: SelectedRoute?
    @State private var shownCluster: MapClusterItems?
    /// シートを出しているか。中身の高さを測ってから出すため、選択とは別に持つ
    @State private var isSheetShown = false
    /// 下に浮かべている再生中のバー・案内カードの高さ。地図の安全領域をその分空け、Mapsの表記をその上に出す
    @State private var bottomBarHeight: CGFloat = 0
    /// 地図を指で動かしたので、地図が止まったらシートを引っ込める。
    /// 動かし始めた瞬間に引っ込めると、シートの閉じるアニメーションの間 iOS が触れた操作を止めるので、
    /// 動かしている途中の地図が止まり（ガクッとなり）、地図の下の余白も途中で変わって中心がずれていた
    @State private var closesSheetWhenMapStops = false
    /// シートの上端と画面の下端（画面全体の座標）。シートを指で引き下げたときに、Mapsの表記と縮んだバーを追従させる
    /// シートの上端（出入り・引き下げの間は毎フレーム変わる）。地図の画面全体を毎フレーム描き直すと重いので、
    /// 画面の状態には持たず、下のバーだけが読む（`SheetFollowingBar`）
    @State private var sheetTracker = SheetTracker()
    @State private var screenBottom: CGFloat = 0
    @State private var bottomSafeArea: CGFloat = 0

    private var coordinator: RecordingCoordinator { model.coordinator }
    /// 過去の記録を見ているか（「すべて」か記録閲覧モード）
    private var isShowingHistory: Bool { showAllDays || isBrowsing }
    private var showsLiveTrail: Bool { isPageActive && !isShowingHistory }
    /// 地図の表示だけに使う計算は、地図を見ている間に行う。
    private var canUpdateMap: Bool {
        isMapVisible && isPageActive && scenePhase == .active
            && !isExpandedPlayerPresented && !isPlayerUp && !showsPlayer && !isPlayerOnScreen && musicRoute == nil
    }
    private var selectedID: UUID? { selectedRoute?.request.id }
    private var selected: PlayOverlay? { selectedID.flatMap { overlaysByID[$0] } }

    private var selectionRequest: RouteSelection? {
        guard canUpdateMap, historyIsCurrent, let requestedRouteID, let overlay = overlaysByID[requestedRouteID] else { return nil }
        return RouteSelection(id: requestedRouteID, version: overlay.version)
    }

    var body: some View {
        let canUpdate = canUpdateMap
        let nearbyKey = nearbySearchKey
        let displayKey = canUpdate && !isHeatmapShown ? overlayKey : nil
        let selectionRequest = selectionRequest
        let historyRequest = historyLoadRequest
        let liveTrail = canUpdate && !isShowingHistory
        let heatmapVersion = canUpdate && hasFullHistory && isHeatmapShown ? loadedRecordVersion : nil
        mapPage(displayKey: displayKey)
            .task(id: liveTrail) {
                if liveTrail { await coordinator.observeTrailWhileVisible() }
            }
            .task(id: heatmapVersion) {
                if let heatmapVersion { await loadHeatmap(version: heatmapVersion) }
            }
            .task(id: nearbyKey) {
                if let nearbyKey { await searchNearby(nearbyKey) }
            }
            .task(id: selectionRequest) {
                guard let selectionRequest else { return }
                await loadSelectedRoute(selectionRequest)
            }
            .task(id: historyRequest) {
                guard let historyRequest, loadedHistoryRequest != historyRequest else { return }
                await loadPlays(historyRequest)
            }
    }

    private func mapPage(displayKey: OverlayKey?) -> some View {
        MapReader { proxy in
            ZStack {
            Map(position: $position) {
                // 過去の記録（「すべて」・記録閲覧モード）を見ている間は、今いる所を出さない
                if !isShowingHistory { UserAnnotation() }
                trailContent
                if isHeatmapShown {
                    heatContent
                } else {
                    routeContent
                }
                selectionContent
            }
            .mapControls {
                if !isShowingHistory { MapUserLocationButton() }
                MapCompass()
                MapScaleView()
            }
            // 動かしている間のまとめ直しは1秒に30回まで（曲が多いと重い）。止まったときに必ずもう一度まとめる
            .onMapCameraChange(frequency: .continuous) { context in
                camera.distance = context.camera.distance
                camera.mapCamera = context.camera
                guard canUpdateMap else { return }
                let now = CACurrentMediaTime()
                // 記録閲覧モードで地図を指で動かしたら、上の帯を小さくまとめて地図を広く見せる
                if isBrowsing, !isBrowseBarMinimized, now >= camera.programmaticMoveUntil,
                   Date().timeIntervalSince(browseBarChangedAt) > 0.8 {
                    withAnimation(.snappy(duration: 0.35)) { isBrowseBarMinimized = true }
                }
                guard now - camera.lastCameraUpdateAt >= 1.0 / 30 else { return }
                camera.lastCameraUpdateAt = now
                updateVisibleRouteLines(whileMoving: true)
                // 曲の選択などでカメラを動かすときも線は追従させ、吹き出しは終わったときにまとめる。
                if now >= camera.programmaticMoveUntil { recluster(proxy: proxy) }
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                camera.distance = context.camera.distance
                camera.mapCamera = context.camera
                updateVisibleRouteLines()
                recluster(proxy: proxy)
                closeSheetAfterMapStopped(proxy: proxy, camera: context.camera)
            }
            .onChange(of: selectedID) {
                updateVisibleRouteLines()
                recluster(proxy: proxy)
            }
            .onChange(of: canUpdateMap) { _, canUpdate in
                guard canUpdate else { return }
                updateVisibleRouteLines()
                recluster(proxy: proxy)
            }
            .onChange(of: isPageActive) { _, active in
                if !active { routeLines.suspendNativeRoutes(keepingPreparation: true) }
            }
            .onChange(of: isHeatmapShown) { _, heatmap in
                if heatmap {
                    routeLines.suspendNativeRoutes()
                } else {
                    updateVisibleRouteLines()
                    recluster(proxy: proxy)
                }
            }
            // 地図の表示領域から、UIKit の地図にタップと長押しを直接つなぐ。
            // 地図の慣性を止める最初のタップも、吹き出しと同じ画面座標で受け取る。
            .background {
                MapTapCatcher(suppressesEdgeEffect: canUpdateMap,
                              onTap: { point in handleTap(at: point, proxy: proxy) },
                              onLongPress: { point in handleLongPress(at: point, proxy: proxy) },
                              onMapChange: { map in
                                  camera.mapView = map
                                  routeLines.connect(to: map)
                              })
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // 下のバーやシートの分だけ地図の安全領域を空け、Mapsの表記と選んだルートが隠れないようにする。
            // シートが出入りする・引っ張られる間も、その上端に合わせて動く（アニメーションは付けない＝ずれない）
            .safeAreaPadding(.bottom, isLandscape ? 0 : mapBottomInset)
            // 横向きは、左の列（パネルと再生中のバー）の分だけ空け、選んだルートと Maps の表記がその右に出るようにする
            .safeAreaPadding(.leading, isLandscape && hasLeftColumn ? Self.landscapeColumnWidth + 16 : 0)
            .onGeometryChange(for: CGSize.self) { geometry in
                CGSize(width: geometry.size.width, height: geometry.size.height - geometry.safeAreaInsets.top - geometry.safeAreaInsets.bottom)
            } action: { size in
                if mapVisibleHeight != size.height { mapVisibleHeight = size.height }
                updateVisibleRouteLines()
            }
            // 横向きでは、地図は左の列の分だけ安全領域を空けているので、SwiftUI はその分（画面の左側）を地図の外とみなし、
            // そこでのスワイプ・ピンチが地図に届かない（地図の UIKit の部品自体は画面いっぱいにある）。
            // 画面いっぱいの透明な層を重ね、触れた所をそのまま地図の部品に渡す
            if isLandscape && hasLeftColumn {
                MapTouchForwarder(map: { [camera] in camera.mapView })
                    .ignoresSafeArea()
            }
            }
            // タップ・ピンチ・ドラッグは、地図を包む画面いっぱいの枠で受ける。地図は安全領域を空けた分だけ枠が内側に寄るので、
            // 地図に付けると、横向きで左の列の分（画面の左側）のタップが届かない
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            // 地図を動かしたらシートを引っ込める
            .simultaneousGesture(MagnifyGesture()
                .updating($isPinching) { _, pinching, _ in pinching = true }
                .onChanged { _ in
                    camera.lastPinchAt = CACurrentMediaTime()
                    mapGestured()
                }
                .onEnded { _ in camera.lastPinchAt = CACurrentMediaTime() })
            .simultaneousGesture(DragGesture(minimumDistance: 8)
                .onChanged { _ in mapGestured() })
            .onAppear { isMapVisible = true }
            .onDisappear {
                isMapVisible = false
                routeLines.suspendNativeRoutes(keepingPreparation: scenePhase != .background)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { routeLines.discardSuspendedRoutes() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                routeLines.discardSuspendedRoutes()
            }
            .task(id: displayKey) {
                guard let displayKey else { return }
                await prepareOverlays(for: displayKey, proxy: proxy)
            }
        }
        // プレイヤーの曲名・アーティスト名から移る、アルバム・アーティストのページ（下に再生中のバー。タップするとプレイヤーを開く）。
        // そのページの中からさらに移るとき（アーティストのページから作品へ、など）も同じページを使う
        .scopedDestination(item: $musicRoute, "route") { musicPage($0) }
        .nearbySongsSheet($nearby)
        // 詳細シートとは別の画面に付ける（同じ画面に2つ付けると片方しか出ない）
        .background {
            Color.clear
                // 画面の上端まで使う。下に引いて閉じる動きはプレイヤー側で付ける
                .onChange(of: showsPlayer) { _, shown in if !shown { isPlayerUp = false } }
                .fullScreenCover(isPresented: $showsPlayer, onDismiss: {
                    isPlayerUp = false
                    isPlayerOnScreen = false
                }) {
                    PlayerSheet(onClose: { showsPlayer = false }, systemDismiss: playerZoom != nil, onShow: showMusic)
                        .modifier(PlayerZoomDestination(namespace: playerZoom))
                        // 地図のページの上端の指定（`softTopEdge()`）を、プレイヤーには持ち込まない
                        .systemTopEdge()
                        .presentationBackground(.clear)
                        // 実際に画面に出ているか。閉じた知らせ（onDismiss）が届かなくても、消えたらフラグを戻す
                        .onAppear { isPlayerOnScreen = true }
                        .onDisappear {
                            isPlayerOnScreen = false
                            showsPlayer = false
                            isPlayerUp = false
                        }
                }
        }
        // 地図の上端はマップアプリと同じく、下に向かって薄れていくぼかしにする（帯のようなバーの背景は出さない）
        .hiddenNavigationBarBackground()
        .mapsLikeTopEdge()
        // 別の画面へ移るときはシートを閉じる
        .onDisappear {
            closeSheet()
            nearbyRequest = nil
        }
        // ほかのページへ送ったときも閉じる（横に並べたページは消えないので onDisappear が呼ばれない）
        .onChange(of: isPageActive) { _, active in
            if !active {
                closeSheet()
                nearbyRequest = nil
            }
        }
        .onChange(of: RecordChanges.shared.deletions) { heatmap = nil }
        // ホーム・Apple Music のページで再生中のバーなどをタップした（プレイヤーはこの画面が出す）
        .onChange(of: navigation?.mapPlayerRequest) { openPlayer() }
        // 地図の安全領域には入れず、上に重ねる（安全領域に入れると、帯の出し入れや大きさが変わるたびに地図全体がずれる）。
        // 地図を合わせるときは、帯で隠れる分を上に空ける（`fitVisibleRoutes`）
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if isBrowsing {
                    browseBar
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { browseBarHeight = $0 }
                        .transition(.move(edge: .top).combined(with: .opacity))
                } else if isPausedAtHome {
                    homePauseBadge
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.3), value: isPausedAtHome)
        }
        // 記録閲覧モードで日付・時間帯を変えたら、見えている曲が収まるように地図を動かす
        .onChange(of: halfDay) { if isBrowsing { fitVisibleRoutes() } }
        .onChange(of: browseDay) { if isBrowsing { fitVisibleRoutes() } }
        // タブの切り替えが済んでから、指定された日を記録閲覧モードで開く。
        .onChange(of: isPageActive ? model.mapDayRequest : nil, initial: true) { _, day in
            guard let day, isPageActive, model.mapDayRequest == day else { return }
            model.mapDayRequest = nil
            showAllDays = true
            startBrowsing(day: day)
        }
        // 日付・時間帯を変えたときに軽く手応えを返す
        .sensoryFeedback(.selection, trigger: browseDay)
        .sensoryFeedback(.selection, trigger: halfDay)
        // 地図の安全領域とは別に重ねる（バーの変形のアニメーションで地図やMapsの表記が動かないように）
        // 向きの切り替えは iOS の回転に任せる（別にアニメーションを付けると、バーが回転と別に飛んで見える）
        .overlay(alignment: isLandscape ? .bottomLeading : .bottom) {
            if isLandscape { landscapeColumn } else { bottomBar }
        }
        .onChange(of: isLandscape) { rotated() }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY + $0.safeAreaInsets.bottom } action: {
            screenBottom = $0
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomSafeArea = $0 }
        .toolbar {
            // 切り替え自体がガラスなので、ツールバーの共通のガラスは重ねない（二重に見える）
            // 記録閲覧モードの間も出したままにする（「すべて」の中のモードなので「すべて」を選んだまま。
            // 「今日」を選ぶとモードを終えて今日に戻る）
            if #available(iOS 26.0, *) {
                ToolbarItem(placement: .topBarLeading) { dayPicker }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarLeading) { dayPicker }
            }
            // 記録閲覧モード: 日付と時間帯を選んで、その間に聴いた曲と歩いた道を見る。
            // 「すべて」を選んだときだけ出す（今日だけを見ているときは要らない）
            if showAllDays && !isBrowsing {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.snappy(duration: 0.3)) { showsHeatmap.toggle() }
                    } label: {
                        Image(systemName: "flame")
                            .symbolVariant(showsHeatmap ? .fill : .none)
                            .foregroundStyle(showsHeatmap ? Color.orange : Color.primary)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .accessibilityLabel(showsHeatmap ? "曲を聴いた所の濃淡を隠す" : "曲を聴いた所の濃淡")
                    .accessibilityAddTraits(showsHeatmap ? .isSelected : [])
                }
            }
            if showAllDays || isBrowsing {
                ToolbarItem(placement: .topBarTrailing) {
                    // 入っている間は色を付けて、もう一度押すと終える（切り替えのボタン）
                    Button {
                        isBrowsing ? endBrowsing() : startBrowsing()
                    } label: {
                        Image(systemName: "calendar")
                            .symbolVariant(isBrowsing ? .fill : .none)
                            .foregroundStyle(isBrowsing ? Color.accentColor : Color.primary)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .accessibilityLabel(isBrowsing ? "記録閲覧モードを終える" : "記録閲覧モード")
                    .accessibilityAddTraits(isBrowsing ? .isSelected : [])
                }
            }
        }
        // 出す前に中身の高さを測る（出してから高さが変わると、シートが2段階で動いてもたつく）
        .background(alignment: .top) {
            let width = sheetActualWidth ?? sheetContentWidth
            sheetContent(measurementWidth: width)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: width)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if height > 0 { sheetHeight = max(height, Self.minimumSheetHeight) }
                }
                .hidden()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        // 横向きではシートを出さない（左のパネルで出す）。向きを変えたときは、選んだ曲のままシートとパネルを入れ替える
        .sheet(isPresented: Binding(get: { isSheetShown && !isLandscape && !isRotating && !isPlayerUp },
                                    set: { if !$0 && !isLandscape && !isRotating && !isPlayerUp { closeSheet() } }),
               onDismiss: {
                   sheetTracker.top = nil
                   if !isSheetPresented {
                       shownRoute = nil
                       shownCluster = nil
                   }
                   if opensPlayerAfterDismiss {
                       opensPlayerAfterDismiss = false
                       presentPlayer()
                   }
               }) {
            sheetContent()
                .fixedSize(horizontal: false, vertical: true)
                // 下限の高さより低い中身は上に寄せる
                .frame(maxHeight: .infinity, alignment: .top)
                // 指で引き下げている間も上端を追う（Mapsの表記と縮んだバーを一緒に動かす）
                .background(SheetTopReader(height: sheetHeight) { [sheetTracker] in sheetTracker.top = $0 })
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    // 縦向きで出ているときの幅だけ覚える（回っている途中の幅は使わない）
                    if width > 0, !isRotating, !isLandscape { sheetActualWidth = width }
                }
                // 高さが変わったら、今の高さを選んだ状態にそろえる（選んでいる高さが外れると、低いまま残ることがある）
                .presentationDetents([.height(sheetHeight)],
                                     selection: Binding(get: { .height(sheetHeight) }, set: { _ in }))
                .presentationBackgroundInteraction(.enabled(upThrough: .height(sheetHeight)))
                .presentationDragIndicator(.visible)
        }
        .onChange(of: isSheetPresented) { _, presented in
            if presented {
                syncShownContent()
                // 中身を差し替えて高さを測り終えてから出す
                DispatchQueue.main.async { if isSheetPresented { isSheetShown = true } }
            } else {
                isSheetShown = false
            }
        }
        .onChange(of: selectedID) { if isSheetPresented { syncShownContent() } }
        .onChange(of: clusterIDs) { if isSheetPresented { syncShownContent() } }
        .onChange(of: selectedID) {
            scrub.position = 0
            guard let camera = selectedRoute?.detailCameraPosition else { return }
            // シートが上がるのと同じ速さ・同じ動き方で、ルートをシートの上の空いた所へ映す
            // （地図の下の余白は、シートの高さを測り終えた次の描画で決まるので、その後に動かす）
            moveCamera(to: camera, duration: Self.sheetMotionDuration)
        }
    }

    private var isSheetPresented: Bool { selected != nil || clusterIDs != nil }

    /// 左にパネルを浮かべる作り（横向きの iPhone・iPhone Duo を折りたたんだときの横向き、または開いたとき）
    private var isLandscape: Bool { verticalSizeClass == .compact || horizontalSizeClass == .regular }

    /// シートの高さの下限。iOS 27 は低いシートを細い丸いカプセルの形に縮めて出し、中身が切れる
    /// （その場で聴いた曲はシークバーがないので低くなる）。中身が低くても、この高さで出して上に寄せる
    static let minimumSheetHeight: CGFloat = 130

    /// 横向きの左の列の幅（パネルと再生中のバー）
    private static let landscapeColumnWidth: CGFloat = 360

    /// 横向きで左の列に何か出ているか
    private var hasLeftColumn: Bool {
        isSheetPresented || coordinator.isRecording || model.recordingBlocker != nil
    }

    /// 横向きの左の列。上に曲のパネル（選んだときだけ）、下に案内カードと再生中のバー（マップアプリの横向きと同じ）
    private var landscapeColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isSheetPresented {
                landscapePanel
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Spacer(minLength: 0)
            if !isSheetPresented {
                recordingNotice
                    .transition(.opacity)
            }
            if coordinator.isRecording {
                // 歌詞はバーのすぐ上・右寄せ（パネルを出している間は、上がパネルなので出さない）
                if !isSheetPresented {
                    MapLyricsPill(maxWidth: Self.landscapeColumnWidth, isVisible: !showsPlayer, onTap: openPlayer)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.opacity)
                }
                if showsNowPlayingBar {
                    NowPlayingBar(nowPlaying: coordinator.nowPlaying, compactness: 0, onTap: openPlayer)
                }
            }
        }
        .frame(width: Self.landscapeColumnWidth)
        .padding(.leading, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .animation(.snappy(duration: 0.3), value: isSheetPresented)
        .animation(.snappy(duration: 0.3), value: model.recordingBlocker)
    }

    /// 横向きの曲のパネル。中身はシートと同じ。高さが足りなければ中で送る
    private var landscapePanel: some View {
        ViewThatFits(in: .vertical) {
            panelContent
            ScrollView { panelContent }
                .scrollIndicators(.hidden)
        }
        // 閉じるのは地図をタップ・動かしたとき（縦向きのシートと同じ。右上は曲詳細の Apple Music のアイコンが使う）
        .glassCard(cornerRadius: 26)
    }

    private var panelContent: some View {
        sheetContent()
            .padding(.bottom, 16)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// シートの中身。一覧と詳細の切り替えはぼかしながら入れ替える
    @ViewBuilder
    private func sheetContent(measurementWidth: CGFloat? = nil) -> some View {
        let shownSelected = shownRoute.flatMap { overlaysByID[$0.request.id] }
        let measuring = measurementWidth != nil
        @Bindable var scrub = scrub
        ZStack(alignment: .top) {
            if let shownSelected, let shownRoute {
                PlayDetailSheet(overlay: shownSelected, facts: shownRoute.facts, scrubMs: measuring ? .constant(0) : $scrub.position,
                                siblings: shownCluster, measuring: measuring, onSwitch: { requestedRouteID = $0 })
                    .transition(.blurReplace)
            } else if let shownCluster {
                ClusterPickerSheet(items: shownCluster, measurementWidth: measurementWidth,
                                   onSelect: { requestedRouteID = $0 })
                    .transition(.blurReplace)
            }
        }
        .animation(measuring ? nil : .snappy(duration: 0.25), value: shownRoute == nil)
    }

    /// シートの中身の幅（iOS 26 以降のシートは画面の端から少し離れて浮かぶ）
    private var sheetContentWidth: CGFloat {
        // シートは縦向きでしか出さないので、横向きの間も縦向きの幅で測っておく（縦に戻したときすぐ正しい高さで出せる）
        let bounds = UIScreen.main.bounds
        let screen = min(bounds.width, bounds.height)
        if #available(iOS 26.0, *) { return screen - 18 }
        return screen
    }

    private func syncShownContent() {
        shownRoute = selectedRoute
        if shownCluster?.memberIDs != clusterIDs {
            shownCluster = clusterIDs.map { MapClusterItems(memberIDs: $0, overlaysByID: overlaysByID) }
        }
    }


    private var dayPicker: some View {
        Picker("表示", selection: Binding(
            get: { showAllDays },
            set: { all in
                // 記録閲覧モードの間に「今日」を選んだら、モードを終えて今日の記録に合わせる
                let leavesBrowsing = isBrowsing && !all
                if leavesBrowsing { endBrowsing(restoresCamera: false) }
                withAnimation(.snappy(duration: 0.3)) { showAllDays = all }
                if leavesBrowsing { fitVisibleRoutes() }
            })) {
            Text("今日").tag(false)
            Text("すべて").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(width: 140)
    }

    // MARK: - 記録閲覧モード

    /// 記録閲覧モードの上の帯。日付を前後に送る・選ぶ、時間帯（終日・午前・午後）を切り替える、閉じる。
    /// 地図を指で動かすと、日付・時間帯・曲数だけの小さな丸い帯にまとめる（タップで元に戻す）。
    /// 同じガラスの形を変えて、大きい帯と小さい帯の間をつなぐ
    private var browseBar: some View {
        let minimized = isBrowseBarMinimized
        return ZStack {
            if minimized {
                minimizedBrowseBar
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            } else {
                fullBrowseBar
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .frame(maxWidth: minimized ? nil : .infinity)
        .glassCard(cornerRadius: minimized ? 22 : 24)
        .contentShape(RoundedRectangle(cornerRadius: minimized ? 22 : 24, style: .continuous))
        // 帯を左右になぞっても日を送れる（左へなぞると次の日、右へなぞると前の日。写真アプリと同じ向き）。
        // 帯の余白でも受けられるよう全体を当たりにし、ボタンや切り替えの操作とも両立させる
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
            let dx = value.translation.width
            guard !isBrowseBarMinimized, abs(dx) > 50, abs(dx) > abs(value.translation.height) * 1.5 else { return }
            stepBrowseDay(dx < 0 ? 1 : -1)
        })
        .padding(.horizontal, 16)
        .animation(.snappy(duration: 0.35), value: minimized)
        .animation(.snappy(duration: 0.3), value: browseDay)
        .animation(.snappy(duration: 0.3), value: halfDay)
    }

    /// 小さくまとめた帯。タップで元の大きさに戻す
    private var minimizedBrowseBar: some View {
        Button {
            browseBarChangedAt = Date()
            withAnimation(.snappy(duration: 0.35)) { isBrowseBarMinimized = false }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "calendar")
                Text("\(Self.dayLabel(browseDay))・\(halfDay.label)")
                    .contentTransition(.numericText())
                Text(browseSummary)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("記録閲覧の絞り込み: \(Self.dayLabel(browseDay))、\(halfDay.label)、\(browseSummary)")
        .accessibilityHint("開く")
    }

    private var fullBrowseBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                Button { stepBrowseDay(-1) } label: {
                    Image(systemName: "chevron.left").frame(width: 36, height: 36)
                }
                .disabled(olderDay == nil)
                .accessibilityLabel("前の日")
                Menu {
                    // 日ごとの曲数も出す（どの日にどれだけ聴いたかが選ぶ前に分かる）
                    Picker("日付", selection: Binding(get: { browseDay }, set: selectBrowseDay)) {
                        ForEach(recordedDayCounts, id: \.day) { entry in
                            Text("\(Self.dayLabel(entry.day))　\(entry.count)曲").tag(entry.day)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(Self.dayLabel(browseDay)).contentTransition(.numericText())
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                    }
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .menuOrder(.fixed)
                Button { stepBrowseDay(1) } label: {
                    Image(systemName: "chevron.right").frame(width: 36, height: 36)
                }
                .disabled(newerDay == nil)
                .accessibilityLabel("次の日")
            }
            .font(.body.weight(.semibold))
            Picker("時間帯", selection: $halfDay) {
                ForEach(HalfDay.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(browseSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
        }
        .padding(12)
    }

    /// 見えている曲数と歩いた距離
    private var browseSummary: String {
        guard hasFullHistory else { return "" }
        let plays = visiblePlays
        guard !plays.isEmpty else { return "この時間帯の記録はありません" }
        let meters = plays.reduce(0) { $0 + ($1.distanceMeters ?? 0) }
        return "\(plays.count)曲・\(TimeText.distance(meters))"
    }

    private var olderDay: Date? { recordedDayCounts.first { $0.day < browseDay }?.day }
    private var newerDay: Date? { recordedDayCounts.last { $0.day > browseDay }?.day }

    private func stepBrowseDay(_ direction: Int) {
        guard let day = direction < 0 ? olderDay : newerDay else { return }
        selectBrowseDay(day)
    }

    private func selectBrowseDay(_ day: Date) {
        selectsLatestBrowseDayWhenReady = false
        browseDay = day
    }

    /// 記録閲覧モードを始める。いちばん新しい記録の日の終日から見る。
    /// 始める前の見え方を覚えておき、終えたら戻す
    private func startBrowsing(day: Date? = nil) {
        if isBrowsing, let day {
            // 閲覧中に別の日を頼まれた（記録の一覧の「地図で開く」）
            selectBrowseDay(Calendar.current.startOfDay(for: day))
            halfDay = .allDay
            return
        }
        guard !isBrowsing else { return }
        closeSheet()
        cameraBeforeBrowsing = camera.mapCamera
        selectsLatestBrowseDayWhenReady = day == nil && !hasFullHistory
        browseDay = day.map { Calendar.current.startOfDay(for: $0) }
            ?? recordedDayCounts.first?.day ?? Calendar.current.startOfDay(for: Date())
        halfDay = .allDay
        browseBarChangedAt = Date()
        isBrowseBarMinimized = false
        withAnimation(.snappy(duration: 0.35)) { isBrowsing = true }
        fitVisibleRoutes()
    }

    /// 記録閲覧モードを終える。始める前の見え方に戻す（「今日」に移るときは今日の記録に合わせる）
    private func endBrowsing(restoresCamera: Bool = true) {
        guard isBrowsing else { return }
        closeSheet()
        fitTask?.cancel()
        selectsLatestBrowseDayWhenReady = false
        browseBarChangedAt = Date()
        withAnimation(.snappy(duration: 0.35)) { isBrowsing = false }
        if restoresCamera, let saved = cameraBeforeBrowsing {
            camera.programmaticMoveUntil = CACurrentMediaTime() + 0.6
            withAnimation(.snappy(duration: 0.5)) { position = .camera(saved) }
        } else if restoresCamera {
            fitVisibleRoutes()
        }
        cameraBeforeBrowsing = nil
    }

    private func openPlayer() {
        // 出しているかは showsPlayer で決める（isPlayerUp は onDismiss で戻すが、「…」のメニューを開いたまま
        // 閉じると onDismiss が呼ばれず、true のまま残ってバーを押しても開かなくなっていた）
        guard !(showsPlayer && isPlayerOnScreen) else { return }
        // 出すことにはなっているのに画面に出ていない（メニューを閉じている最中などで出し損ねた）ときは、出し直す
        if showsPlayer {
            showsPlayer = false
            Task { @MainActor in presentPlayer() }
            return
        }
        // 横向きはシートを出していない（左のパネル）ので、閉じ終わりを待たずに開く（待つと開かない）。
        // 横向きのパネルは開いたまま残す（プレイヤーを閉じて横向きに戻ったら、続きを見られる）
        if isSheetShown && !isLandscape {
            opensPlayerAfterDismiss = true
            closeSheet()
            // シートを閉じ終わった知らせが届かないこともある。少し待っても開いていなければ、そのまま開く
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(0.8))
                if opensPlayerAfterDismiss {
                    opensPlayerAfterDismiss = false
                    presentPlayer()
                }
            }
        } else {
            presentPlayer()
        }
    }

    /// プレイヤーを閉じて、アルバム・アーティストのページへ移る（閉じ終わってから移る。閉じる途中で移ると、
    /// プレイヤーが閉じきらないうちに画面が切り替わって見える）。ページから開いたプレイヤーなら、そのページを置き換える
    private func showMusic(_ route: MusicRoute) {
        showsPlayer = false
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.45))
            closeSheet()
            // ほかのページからプレイヤーを開いていたときは、Apple Music のページで開く（地図のページは隠れている）
            if !isPageActive, let navigation {
                navigation.openMusic(route)
            } else {
                musicRoute = route
            }
        }
    }

    private func musicPage(_ route: MusicRoute) -> some View {
        MusicPage(route: route, onOpenPlayer: openPlayer)
    }

    /// プレイヤーを出す（横向きにも対応しているので、向きはそのまま）
    private func presentPlayer() {
        isPlayerUp = true
        showPlayerCover()
        // 別の画面を閉じている最中などで出し損ねたら、もう一度だけ出し直す
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard showsPlayer, !isPlayerOnScreen else { return }
            showsPlayer = false
            try? await Task.sleep(for: .seconds(0.1))
            isPlayerUp = true
            showPlayerCover()
        }
    }

    /// バーから広げるときは、広がる動きをプレイヤー自身が付けるので、システムの下から出る動きは止める
    private func showPlayerCover() {
        guard playerZoom != nil else { showsPlayer = true; return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { showsPlayer = true }
    }

    /// 向きが変わったとき。回り終わるまで縦向きのシートを待たせ、選んでいるルートを新しい画面の形に合わせて映し直す
    private func rotated() {
        isRotating = true
        rotationCount += 1
        let count = rotationCount
        Task { @MainActor in
            // 画面の大きさが変わり終わるまで待つ（端末によって回転にかかる時間が違う。
            // 途中で縦向きのシートを出すと、横向きの細いシートの形のまま残る）
            try? await Task.sleep(for: .milliseconds(350))
            var last = Self.windowSize()
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(80))
                let size = Self.windowSize()
                if size == last { break }
                last = size
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard count == rotationCount else { return }
            isRotating = false
            guard !isPlayerUp, let camera = selectedRoute?.detailCameraPosition else { return }
            withAnimation(.snappy(duration: 0.4)) { position = camera }
        }
    }

    /// 今の画面（ウィンドウ）の大きさ
    private static func windowSize() -> CGSize {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.windows.first { $0.isKeyWindow }?.bounds.size ?? scene?.windows.first?.bounds.size ?? .zero
    }

    private func mapGestured() {
        if requestedRouteID != selectedID { requestedRouteID = selectedID }
        // シートは地図が止まってから引っ込める（指を離して慣性で動き終わったとき）
        if isSheetPresented && !closesSheetWhenMapStops { closesSheetWhenMapStops = true }
    }

    /// 地図の下に空ける余白（再生中のバー・シートの分）
    private var mapBottomInset: CGFloat {
        max(bottomBarHeight, mapSheetInset)
    }

    /// 地図を指で動かし終わったら、シートを引っ込める。地図の下の余白が減ると地図の中心が下へずれるので、
    /// その分だけカメラを動かして、見えている地図をその場に留める（余白とカメラを同時に変えるので、見た目は動かない）
    private func closeSheetAfterMapStopped(proxy: MapProxy, camera current: MapCamera) {
        guard closesSheetWhenMapStops else { return }
        closesSheetWhenMapStops = false
        guard isSheetPresented else { return }
        let before = mapBottomInset
        closeSheet()
        guard !isLandscape else { return }
        let delta = before - mapBottomInset
        guard delta > 0.5, let center = proxy.convert(current.centerCoordinate, to: .local),
              let target = proxy.convert(CGPoint(x: center.x, y: center.y + delta / 2), from: .local) else { return }
        camera.programmaticMoveUntil = CACurrentMediaTime() + 0.2
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            position = .camera(MapCamera(centerCoordinate: target, distance: current.distance,
                                         heading: current.heading, pitch: current.pitch))
        }
    }


    private func closeSheet() {
        closesSheetWhenMapStops = false
        requestedRouteID = nil
        selectedRoute = nil
        clusterIDs = nil
        if isLandscape || !isSheetShown {
            shownRoute = nil
            shownCluster = nil
        }
    }

    // MARK: - 記録を始められないとき

    private func blockerMessage(_ blocker: AppModel.StartBlocker) -> String {
        switch blocker {
        case .locationDenied:
            return "位置情報が許可されていません。設定 > Strolly > 位置情報 で「常に」を選んでください。"
        case .locationRestricted:
            return "スクリーンタイムなどの制限で、このiPhoneでは位置情報を使えません。"
        case .reducedAccuracy:
            return "「正確な位置情報」がオフです。設定 > Strolly > 位置情報 でオンにしてください。"
        case .permissionPending:
            return "位置情報の利用を許可すると、記録が始まります。"
        }
    }

    // MARK: - マップの中身

    /// 今日歩いた軌跡。曲のルートの下に薄く描く（記録できているかが一目で分かる）
    @MapContentBuilder
    private var trailContent: some MapContent {
        if showsLiveTrail {
            ForEach(coordinator.displayTrail) { line in
                if line.geometry.coordinates.count >= 2 {
                    line.geometry.content
                        .stroke(.gray.opacity(0.55),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [2, 5]))
                }
            }
        }
    }

    /// 濃淡を出しているか（「すべて」で炎のボタンを押したとき。記録閲覧モードでは出さない）
    private var isHeatmapShown: Bool { showsHeatmap && showAllDays && !isBrowsing }

    @MapContentBuilder
    private var heatContent: some MapContent {
        ForEach(heatmap?.cells ?? []) { cell in
            MapCircle(center: cell.center, radius: ListeningHeatGrid.cellMeters * 0.75)
                .foregroundStyle(cell.color.opacity(cell.opacity))
        }
    }

    private struct HeatmapSnapshot {
        let version: Int
        let cells: [ListeningHeatGrid.Cell]
    }

    /// 濃淡の升目を数え直す（出したとき・記録が変わったとき）
    private func loadHeatmap(version: Int) async {
        guard isHeatmapShown, canUpdateMap, loadedRecordVersion == version, heatmap?.version != version,
              loadedDeletions == RecordChanges.shared.deletions else { return }
        let deletions = RecordChanges.shared.deletions
        let records = processedPlays
        let cache = routeCache
        let container = modelContext.container
        let worker = Task.detached(priority: .userInitiated) {
            try ListeningHeatmap.cells(for: records, in: container, routes: cache)
        }
        guard let cells = try? await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() }),
              !Task.isCancelled, isHeatmapShown, canUpdateMap,
              loadedRecordVersion == version, RecordChanges.shared.deletions == deletions else { return }
        heatmap = HeatmapSnapshot(version: version, cells: cells)
    }

    @MapContentBuilder
    private var routeContent: some MapContent {
        RecordedRouteLines(layer: routeLines, selectedID: selectedID, selected: selected)
        RouteAnnotations(state: annotations, overlaysByID: overlaysByID, selectedID: selectedID)
    }

    @MapContentBuilder
    private var selectionContent: some MapContent {
        if let selected, let selectedRoute {
            ForEach(selectedRoute.pausePoints.indices, id: \.self) { index in
                let point = selectedRoute.pausePoints[index]
                Annotation("一時停止", coordinate: point.clCoordinate, anchor: .center) {
                    Image(systemName: "pause.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white, selected.color)
                }
                .annotationTitles(.hidden)
            }
            if selectedRoute.facts.hasMovement {
                RouteScrubAnnotation(scrub: scrub, route: selectedRoute.route, color: selected.color)
            }
        }
    }

    // MARK: - オーバーレイ

    private func routeLineViewport(count: Int) -> MapAnnotationViewport? {
        guard count >= MapRouteLineLayer.minimumCount else { return nil }
        // 自動でルート全体にカメラを合わせる場合は、遠方の線も MapKit に渡す。
        if position == .automatic { return nil }
        if position.followsUserLocation && position.fallbackPosition == .automatic,
           camera.mapView?.userLocation.location == nil { return nil }
        return camera.annotationViewport(padding: 20)
    }

    private func updateVisibleRouteLines(whileMoving: Bool = false) {
        guard canUpdateMap, !isHeatmapShown else { return }
        routeLines.update(viewport: routeLineViewport(count: routeLines.count), selection: selectedID, whileMoving: whileMoving)
    }

    private func prepareOverlays(for key: OverlayKey, proxy: MapProxy) async {
        guard displayedOverlayKey != key else { return }
        // 「今日」「すべて」のつまみが動き出してから地図の中身を作る。
        try? await Task.sleep(for: .milliseconds(16))
        guard !Task.isCancelled, canUpdateMap, overlayKey == key else { return }
        #if DEBUG
        let profileStart = MapRouteLineLayer.profilesLines ? CACurrentMediaTime() : nil
        #endif
        let records = visiblePlays
        let previous = displayedOverlayKey?.usesSingleColor == key.usesSingleColor ? displayedOverlayRecords : nil
        let cache = routeCache
        let container = modelContext.container
        let singleColor = key.usesSingleColor
        let worker = Task.detached(priority: .userInitiated) { () throws -> PreparedOverlays? in
            if let previous, previous == records { return nil }
            var overlays: [PlayOverlay] = []
            var byID: [UUID: PlayOverlay] = [:]
            var annotationPoints: [MapAnnotationPoint] = []
            var pointIndices: [GeoPoint: Int] = [:]
            var lines: [MapRouteLine] = []
            var drawn: Set<MapRouteLineCoordinates> = []

            // 同じ場所で聴いた曲は座標を共有する。カメラが動いても、この対応表は作り直さない。
            func pointIndex(for point: GeoPoint?) -> Int? {
                guard let point else { return nil }
                if let index = pointIndices[point] { return index }
                let index = annotationPoints.count
                annotationPoints.append(MapAnnotationPoint(coordinate: point))
                pointIndices[point] = index
                return index
            }

            try cache.forEach(records, in: container) { index, record, geometry in
                let overlay = PlayOverlay(
                    record: record, color: RoutePalette.color(at: singleColor ? 0 : index), geometry: geometry,
                    startPointIndex: pointIndex(for: geometry.start), middlePointIndex: pointIndex(for: geometry.middle)
                )
                overlays.append(overlay)
                if byID[overlay.id] == nil { byID[overlay.id] = overlay }
                let bounds = MapRouteLine.mapBounds(geometry.bounds)
                for (segment, line) in geometry.lines.enumerated() {
                    guard !singleColor || drawn.insert(MapRouteLineCoordinates(points: line.coordinates)).inserted else { continue }
                    lines.append(MapRouteLine(id: .init(playID: overlay.id, segment: segment),
                                              geometry: line, color: overlay.color, bounds: bounds))
                }
            }
            try Task.checkCancellation()
            let annotationIndex = MapAnnotationIndex(points: annotationPoints, overlayCount: overlays.count) {
                (overlays[$0].startPointIndex, overlays[$0].middlePointIndex)
            }
            try Task.checkCancellation()
            let boundsIndex = MapRouteBoundsIndex(count: lines.count) { lines[$0].bounds }
            return PreparedOverlays(overlays: overlays, byID: byID, points: annotationPoints, index: annotationIndex,
                                    lines: lines, boundsIndex: boundsIndex)
        }
        let result: PreparedOverlays?
        do {
            result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        } catch { return }
        guard !Task.isCancelled, canUpdateMap, overlayKey == key else { return }
        guard let result else {
            displayedOverlayKey = key
            return
        }
        #if DEBUG
        if let profileStart {
            let elapsed = Int((CACurrentMediaTime() - profileStart) * 1000)
            AppEventLog.record("mapRoutePreparation", "lines=\(result.lines.count) ms=\(elapsed)")
        }
        #endif
        // 曲の線と吹き出しが多いため、一括で、アニメーションを挟まずに差し替える。
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            overlays = result.overlays
            overlaysByID = result.byID
            if let ids = shownCluster?.memberIDs {
                shownCluster = MapClusterItems(memberIDs: ids, overlaysByID: result.byID)
            }
            annotationPoints = result.points
            annotationIndex = result.index
            camera.annotationCandidates = MapAnnotationIndex.SelectionCache()
            routeLines.replace(with: result.lines, boundsIndex: result.boundsIndex, singleColor: singleColor,
                               viewport: routeLineViewport(count: result.lines.count), selection: selectedID)
            displayedOverlayKey = key
            displayedOverlayRecords = records
            recluster(proxy: proxy)
        }
        if clusterIDs != nil, shownCluster?.overlays.isEmpty == true {
            closeSheet()
        } else if let requestedRouteID, result.byID[requestedRouteID] == nil {
            closeSheet()
        }
    }

    private struct PreparedOverlays: Sendable {
        let overlays: [PlayOverlay]
        let byID: [UUID: PlayOverlay]
        let points: [MapAnnotationPoint]
        let index: MapAnnotationIndex?
        let lines: [MapRouteLine]
        let boundsIndex: MapRouteBoundsIndex?
    }

    private struct RouteSelection: Equatable, Sendable {
        let id: UUID
        let version: Date?
    }

    private struct SelectedRoute: Sendable {
        let request: RouteSelection
        let route: PlayRoute
        let facts: PlayDetailFacts
        let pausePoints: [GeoPoint]
        let bounds: (southWest: GeoPoint, northEast: GeoPoint)?

        var detailCameraPosition: MapCameraPosition? {
            bounds.flatMap { PlayRoute.detailCameraPosition(for: $0) }
        }
    }

    private func loadSelectedRoute(_ request: RouteSelection) async {
        guard !Task.isCancelled, selectedRoute?.request != request, selectionRequest == request else { return }
        let container = modelContext.container
        let worker = Task.detached(priority: .userInitiated) { () throws -> SelectedRoute? in
            guard let route = try MapRouteCache.loadDetail(id: request.id, version: request.version, in: container) else {
                return nil
            }
            try Task.checkCancellation()
            return SelectedRoute(request: request, route: route, facts: PlayDetailFacts(route: route),
                                 pausePoints: route.pausePoints, bounds: route.bounds)
        }
        guard let selection = try? await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() }),
              !Task.isCancelled, selectionRequest == request else { return }
        selectedRoute = selection
        syncShownContent()
    }

    /// レイアウトのたびに全件を走査せず、記録や表示範囲が変わったときだけルートを作り直す。
    private struct OverlayKey: Equatable {
        let recordVersion: Int
        let day: Date?
        let halfDay: HalfDay?

        var usesSingleColor: Bool { day == nil }
    }

    private var historyIsCurrent: Bool { loadedDeletions == RecordChanges.shared.deletions }
    private var hasFullHistory: Bool { loadedHistoryRequest?.scope == .all }

    private struct HistoryLoadRequest: Equatable, Sendable {
        let version: Int
        let calendar: Calendar
        let scope: MapHistoryUpdate.Scope
    }

    private var historyLoadRequest: HistoryLoadRequest? {
        guard canUpdateMap else { return nil }
        let calendar = Calendar.current
        // 一度開いた過去の記録は、表示を切り替えても差分更新に使う。
        let scope: MapHistoryUpdate.Scope = isShowingHistory || hasFullHistory
            ? .all : .since(calendar.startOfDay(for: .now))
        return HistoryLoadRequest(version: RecordChanges.shared.version, calendar: calendar, scope: scope)
    }

    /// 読んだ記録。ほかの画面で記録を消したあとは、読み直すまで空（消えた記録に触らない）
    private var processedPlays: [MapPlayRecord] {
        historyIsCurrent ? (loadedHistory?.plays ?? []) : []
    }

    private var visiblePlays: [MapPlayRecord] {
        guard historyIsCurrent, !isShowingHistory || hasFullHistory, let loadedHistory else { return [] }
        let calendar = Calendar.current
        if isBrowsing {
            return loadedHistory.records(on: browseDay, during: halfDay, calendar: calendar)
        }
        if showAllDays { return loadedHistory.plays }
        return loadedHistory.records(startingAt: calendar.startOfDay(for: Date()))
    }

    private var overlayKey: OverlayKey? {
        // 履歴の更新中は、空の配列でルートを置き換えず、次のスナップショットを待つ。
        guard historyIsCurrent, !isShowingHistory || hasFullHistory, let loadedRecordVersion else { return nil }
        let day = isBrowsing ? browseDay : (showAllDays ? nil : Calendar.current.startOfDay(for: Date()))
        return OverlayKey(recordVersion: loadedRecordVersion, day: day, halfDay: isBrowsing ? halfDay : nil)
    }

    /// 記録し終えた曲を読み、日ごとの曲数を数える
    private func loadPlays(_ request: HistoryLoadRequest) async {
        guard historyLoadRequest == request, !Task.isCancelled else { return }
        let container = modelContext.container
        let changes = RecordChanges.shared
        let deletions = changes.deletions
        // 地図の履歴は値だけのスナップショットなので、削除後も差分を適用する元に使える。
        let canPatch = loadedHistoryRequest?.calendar == request.calendar && loadedHistoryRequest?.scope == request.scope
        let previous = canPatch ? loadedHistory : nil
        let previousDayCounts = recordedDayCounts
        let changedIDs = canPatch ? loadedHistoryRequest.flatMap { changes.playIDsChanged(after: $0.version) } : nil
        #if DEBUG
        let profileStart = MapRouteLineLayer.profilesLines ? CACurrentMediaTime() : nil
        #endif
        let worker = Task.detached(priority: .userInitiated) {
            try MapHistoryUpdate.read(in: container, calendar: request.calendar, scope: request.scope, previous: previous,
                                      previousDayCounts: previousDayCounts, changedIDs: changedIDs)
        }
        guard let update = try? await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() }),
              !Task.isCancelled, historyLoadRequest == request, deletions == changes.deletions else { return }
        #if DEBUG
        if let profileStart {
            let elapsed = Int((CACurrentMediaTime() - profileStart) * 1000)
            let read = update.patchedCount.map { "partial=\($0)" } ?? "full"
            let scope = request.scope == .all ? "all" : "today"
            AppEventLog.record("mapHistoryLoad", "version=\(request.version) \(scope) \(read) changed=\(update.history != nil) ms=\(elapsed)")
        }
        #endif
        let loadedFullHistoryForFirstTime = request.scope == .all && !hasFullHistory
        loadedHistoryRequest = request
        let deletionChanged = loadedDeletions != deletions
        loadedDeletions = deletions
        guard update.history != nil || deletionChanged else { return }
        if let history = update.history { loadedHistory = history }
        if let counts = update.dayCounts { recordedDayCounts = counts }
        loadedRecordVersion = request.version
        if loadedFullHistoryForFirstTime && isBrowsing {
            if selectsLatestBrowseDayWhenReady {
                selectsLatestBrowseDayWhenReady = false
                if let latest = recordedDayCounts.first?.day { browseDay = latest }
            }
            fitVisibleRoutes()
        }
    }

    private static func dayLabel(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "今日" }
        if calendar.isDateInYesterday(day) { return "昨日" }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: Date())
        let style = Date.FormatStyle(locale: Locale(identifier: "ja_JP")).month(.defaultDigits).day().weekday(.short)
        return day.formatted(sameYear ? style : style.year(.defaultDigits))
    }

    /// 見えている曲のルートがすべて収まるように地図を動かす。
    /// 地図の上の吹き出し（overlays）は少しあとで作り直されるので、それを待たずに、これから見える曲から決める。
    /// 続けて呼ばれたとき（日付を送り続けた等）は、最後の1回だけ動かす
    private func fitVisibleRoutes() {
        closeSheet()
        fitTask?.cancel()
        // 上の帯が出きって（引っ込みきって）から合わせる。途中だと、帯の下に隠れる所まで含めて合わせてしまう
        let settle = 0.35 - Date().timeIntervalSince(browseBarChangedAt)
        fitTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(settle, 0.05)))
            guard !Task.isCancelled, isPageActive, let key = overlayKey else { return }
            let records = visiblePlays
            let cache = routeCache
            let container = modelContext.container
            let worker = Task.detached(priority: .userInitiated) {
                try cache.cameraBounds(for: records, in: container)
            }
            guard let bounds = try? await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() }),
                  !Task.isCancelled, isPageActive, overlayKey == key else { return }
            // 記録がない時間帯は動かさない（何もない所へ飛ばない）
            // 上に重ねた帯で隠れる分を空けて合わせる（帯は地図の安全領域に入れていない）
            let covered = isBrowsing && mapVisibleHeight > 0 ? min(0.5, (browseBarHeight + 8) / mapVisibleHeight) : 0
            guard let camera = PlayRoute.cameraPosition(forBounds: bounds, padding: 0.15, topCoveredFraction: covered) else { return }
            self.camera.programmaticMoveUntil = CACurrentMediaTime() + 0.6
            withAnimation(.snappy(duration: 0.5)) { position = camera }
        }
    }

    // MARK: - タップ

    /// 長押しした辺りで聴いた曲を、全部の日から探して出す。範囲は地図の縮尺に合わせる（近づけて見ているほど狭い）
    private func handleLongPress(at point: CGPoint, proxy: MapProxy) {
        guard acceptsPointGesture, let coordinate = proxy.convert(point, from: .global).map(GeoPoint.init) else { return }
        closeSheet()
        let radius = min(max(camera.distance * 0.06, 60), 600)
        nearbyRequest = NearbySearchRequest(point: coordinate, radius: radius)
    }

    private var nearbySearchKey: NearbySearchKey? {
        guard canUpdateMap, let nearbyRequest else { return nil }
        let changes = RecordChanges.shared
        return NearbySearchKey(request: nearbyRequest, version: changes.version, deletions: changes.deletions)
    }

    private func searchNearby(_ key: NearbySearchKey) async {
        guard nearbySearchKey == key, !Task.isCancelled else { return }
        let history = hasFullHistory && historyIsCurrent && loadedHistoryRequest?.version == key.version
            ? loadedHistory : nil
        let request = key.request
        let cache = routeCache
        let container = modelContext.container
        let worker = Task.detached(priority: .userInitiated) {
            try NearbySongs.find(near: request.point, radius: request.radius, history: history, in: container, routes: cache)
        }
        guard let results = try? await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() }),
              !Task.isCancelled, nearbySearchKey == key else { return }
        nearby = results
        nearbyRequest = nil
    }

    /// 選択中の曲のルートをタップしたらシークバーをその地点に合わせる。それ以外の所なら選択を外す。
    /// 曲を選ぶのはジャケットの吹き出しだけ（ルートの近くでピンチしたときに勝手に開かないように）
    private func handleTap(at point: CGPoint, proxy: MapProxy) {
        guard acceptsPointGesture else { return }
        // 濃淡を出している間は吹き出しを隠しているので、曲は開かない
        if !isHeatmapShown, let hit = balloonHit(at: point, proxy: proxy) {
            open(hit)
            return
        }
        guard let route = selectedRoute?.route, let coordinate = proxy.convert(point, from: .global).map(GeoPoint.init) else {
            requestedRouteID = nil
            clusterIDs = nil
            return
        }
        // 画面上でおよそ指1本分（ズームに応じて変える）
        let threshold = max(15, camera.distance * 0.04)
        if let hit = route.nearest(to: coordinate), hit.distanceMeters <= threshold {
            withAnimation(.snappy) { scrub.position = Double(hit.songMs) }
        } else {
            closeSheet()
        }
    }

    /// ピンチ中と指を離した直後は、タップ・長押しとして扱わない。
    private var acceptsPointGesture: Bool {
        canUpdateMap && historyIsCurrent && !isPinching && CACurrentMediaTime() - camera.lastPinchAt > 0.25
    }

    /// 吹き出し（下の尖りが曲の真ん中の地点）に当たったか。重なっていれば手前（後に描いた方）を選ぶ
    private func balloonHit(at point: CGPoint, proxy: MapProxy) -> BalloonCluster? {
        for cluster in annotations.value.balloons.reversed() {
            guard let anchor = proxy.convert(cluster.coordinate.clCoordinate, to: .global) else { continue }
            let size = ArtworkBalloon.height(isSelected: cluster.id == selectedID)
            let rect = CGRect(x: anchor.x - size / 2, y: anchor.y - size, width: size, height: size).insetBy(dx: -6, dy: -6)
            if rect.contains(point) { return cluster }
        }
        return nil
    }

    /// 1曲ならその曲を開く。まとまりなら、下のシートにジャケットを再生した順に並べて選んでもらう
    private func open(_ cluster: BalloonCluster) {
        if cluster.memberIDs.count > 1 {
            requestedRouteID = nil
            selectedRoute = nil
            clusterIDs = cluster.memberIDs
        } else {
            clusterIDs = nil
            requestedRouteID = cluster.id
        }
    }

    // MARK: - 吹き出しのまとめ

    #if DEBUG
    private static let profilesAnnotations = ProcessInfo.processInfo.arguments.contains("--profile-map-annotations")
    #endif

    /// 新しい曲から画面上の重なりを調べる。選択中の目印は単独で表示する。
    private func recluster(proxy: MapProxy) {
        guard canUpdateMap, !isHeatmapShown else { return }
        let side = ArtworkBalloon.height(isSelected: false)
        let selectedSide = ArtworkBalloon.height(isSelected: true)
        let points = annotationPoints
        let selected = self.selected
        let selectedID = self.selectedID
        let selectedMiddle = selected?.middlePointIndex
        let selectedStart = selected?.startPointIndex
        #if DEBUG
        let profileStart = Self.profilesAnnotations && annotationIndex != nil ? CACurrentMediaTime() : nil
        #endif
        // 画面の端でも、隣にある吹き出しを含めてまとめられるよう余白を取る。
        let viewport = annotationIndex == nil ? nil : camera.annotationViewport(padding: selectedSide + side * 2)
        let visible = viewport.flatMap {
            annotationIndex?.select(in: $0, points: points, selectedStart: selectedStart, selectedMiddle: selectedMiddle,
                                    reusing: &camera.annotationCandidates)
        }
        let projection = (visible?.points.count ?? points.count) >= MapAnnotationIndex.minimumPointCount
            ? MapAnnotationProjection(map: camera.mapView, proxy: proxy) : nil
        func project(_ point: MapAnnotationPoint) -> AnnotationAnchor {
            .candidate(projection?.point(for: point) ?? proxy.convert(point.coordinate.clCoordinate, to: .local))
        }
        let anchors: AnnotationAnchors
        if let visible {
            var projected: [Int: AnnotationAnchor] = [:]
            projected.reserveCapacity(visible.points.count)
            for index in visible.points {
                projected[index] = project(points[index])
            }
            anchors = .sparse(projected)
        } else {
            anchors = .dense(points.enumerated().map { index, point in
                if let viewport, let mapPoint = point.mapPoint, !viewport.contains(mapPoint),
                   index != selectedMiddle, index != selectedStart {
                    return .outsideViewport
                }
                return project(point)
            })
        }
        #if DEBUG
        let projectionMillis = profileStart.map { Int((CACurrentMediaTime() - $0) * 1000) }
        #endif
        let selectedAnchor = selectedMiddle.flatMap { index -> CGPoint? in
            guard case let .candidate(point) = anchors[index] else { return nil }
            return point
        }
        var balloonGrid = ScreenClusterGrid(side: side)
        var dotGrid = ScreenClusterGrid(side: 12)
        var balloons: [BalloonCluster] = []
        var dots: [DotCluster] = []
        func add(_ overlay: PlayOverlay) {
            let isSelected = overlay.id == selectedID
            if let middleIndex = overlay.middlePointIndex, case let .candidate(anchor) = anchors[middleIndex] {
                if !isSelected, let anchor, let selectedAnchor,
                   abs(selectedAnchor.x - anchor.x) < (side + selectedSide) / 2,
                   anchor.y - selectedAnchor.y < selectedSide, selectedAnchor.y - anchor.y < side {
                    // 選択したジャケットに重なる吹き出しは隠す。
                } else if !isSelected, let anchor,
                          let index = balloonGrid.mergeOrInsert(anchor, index: balloons.count) {
                    balloons[index].memberIDs.append(overlay.id)
                } else {
                    balloons.append(BalloonCluster(id: overlay.id, coordinate: points[middleIndex].coordinate, memberIDs: [overlay.id]))
                }
            }
            if let startIndex = overlay.startPointIndex, case let .candidate(anchor) = anchors[startIndex] {
                if !isSelected, let anchor,
                   dotGrid.mergeOrInsert(anchor, index: dots.count) != nil { return }
                dots.append(DotCluster(id: overlay.id, coordinate: points[startIndex].coordinate, color: overlay.color))
            }
        }
        if let visible {
            for index in visible.overlays { add(overlays[index]) }
        } else {
            for overlay in overlays.reversed() { add(overlay) }
        }
        // 古い順に描いて、新しい曲を手前にする。
        let result = RouteAnnotationState.Value(balloons: Array(balloons.reversed()), dots: Array(dots.reversed()))
        if annotations.value != result { annotations.value = result }
        #if DEBUG
        if let profileStart, let projectionMillis {
            let elapsed = Int((CACurrentMediaTime() - profileStart) * 1000)
            let counts = "projected=\(anchors.projectedCount) total=\(points.count) overlays=\(visible?.overlays.count ?? overlays.count)/\(overlays.count)"
            if counts != camera.lastAnnotationProfile || elapsed >= 32 {
                camera.lastAnnotationProfile = counts
                AppEventLog.record("mapAnnotations", "\(counts) projectionMs=\(projectionMillis) ms=\(elapsed)")
            }
        }
        #endif
    }

    // MARK: - オーバーレイUI

    /// 下に浮かべる案内カードと再生中のバー。シートが出ている間、バーはジャケットだけの丸に縮んでシートの上に乗る。
    /// 縦の位置と縮み具合はシートの上端に毎フレーム合わせる（アニメーションを重ねると、はねたりガクンとずれたりする）。
    /// 毎フレーム変わるのはこのバーだけで、地図の画面は描き直さない（`SheetFollowingBar`）
    private var bottomBar: some View {
        SheetFollowingBar(tracker: sheetTracker, screenBottom: screenBottom, bottomSafeArea: bottomSafeArea,
                          sheetHeight: sheetHeight, gap: Self.compactBarGap) { compactness in
            VStack(spacing: 8) {
                if !isSheetPresented {
                    recordingNotice
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if coordinator.isRecording && !showsNowPlayingBar {
                    // 再生中のバーはタブと横並びで出る（`AppTabs`）。地図には今の1行の歌詞だけ右下に浮かべる。
                    // 高さを取らない所に重ねる（バーの高さは地図の下の余白になるので、歌詞の出入りや折り返しで
                    // 地図と左下の Maps の表記が動かないように）。Maps の表記と重ならないよう、幅は画面の半分ほどまで
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: 0)
                        .overlay(alignment: .bottomTrailing) {
                            MapLyricsPill(widthFraction: 0.55, isVisible: !isSheetPresented && !showsPlayer, onTap: openPlayer)
                                .opacity(isSheetPresented ? 0 : 1)
                                .allowsHitTesting(!isSheetPresented)
                        }
                        .padding(.horizontal, 16)
                } else if coordinator.isRecording {
                    NowPlayingBar(nowPlaying: coordinator.nowPlaying, compactness: compactness,
                                  onTap: openPlayer)
                        // 今の1行の歌詞を、バーの右上に小さく浮かべる。高さは測らない（出入りや折り返しで地図と Maps の表記を動かさない）。
                        // 左下の Maps の表記と重ならないよう右に寄せ、シートが出るとすぐ消す
                        .overlay(alignment: .topTrailing) {
                            MapLyricsPill(isVisible: compactness < 1.0 / 3 && !showsPlayer, onTap: openPlayer)
                                .alignmentGuide(.top) { $0[.bottom] + 8 }
                                .opacity(max(0, 1 - compactness * 3))
                                .allowsHitTesting(compactness == 0)
                        }
                        .padding(.horizontal, 16)
                }
            }
            .animation(.snappy(duration: 0.3), value: isSheetPresented)
            .animation(.snappy(duration: 0.3), value: model.recordingBlocker)
        } onBarHeight: { height in
            if !isSheetPresented && sheetTracker.top == nil { bottomBarHeight = height }
        }
    }

    /// シートの上端と縮んだバーの間（シートは指定の高さより少し上まで来るので、その分も含む）
    private static let compactBarGap: CGFloat = 12

    /// 地図の下に空ける、シートの分の余白。シートの出入りの間も毎フレーム変えず、出し始めに出しきったときの高さにする
    /// （毎フレーム変えると地図が毎フレーム並べ直されてカクつく。出しきったときの高さなら、選んだルートはすぐシートの上に映る）
    private var mapSheetInset: CGFloat {
        guard isSheetPresented, !isLandscape, sheetHeight > 0 else { return 0 }
        return max(0, sheetHeight - bottomSafeArea)
    }

    /// シートが上がる速さ。地図のカメラもこれに合わせて動かす
    private static let sheetMotionDuration: TimeInterval = 0.45

    /// 地図のカメラを動かす。動かしている間は吹き出しのまとめ直しを毎フレームしない（終わったときに1回まとめる）
    private func moveCamera(to target: MapCameraPosition, duration: TimeInterval) {
        camera.programmaticMoveUntil = CACurrentMediaTime() + duration + 0.1
        DispatchQueue.main.async {
            withAnimation(.smooth(duration: duration)) { position = target }
        }
    }

    /// 自宅で記録を休んでいる（記録を始められないときの案内が出ているときは、そちらを出す）
    private var isPausedAtHome: Bool {
        model.recordingBlocker == nil && coordinator.isRecording && coordinator.isPausedAtHome
    }

    /// 自宅で記録を休んでいる間の、上の小さな印（地図をなるべく隠さない）
    private var homePauseBadge: some View {
        Label {
            Text("自宅で記録を休止中")
        } icon: {
            // 設定の「自宅で記録を休む」と同じ色
            Image(systemName: "house.fill").foregroundStyle(.teal)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassCard(cornerRadius: 14)
        .accessibilityElement(children: .combine)
    }

    /// 記録を始められないときと、許可の案内があるときだけ出す
    @ViewBuilder
    private var recordingNotice: some View {
        if let blocker = model.recordingBlocker {
            VStack(spacing: 8) {
                Text(blockerMessage(blocker))
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                if blocker == .permissionPending {
                    Button("位置情報の利用を許可") { model.locationPermission.request() }
                        .glassProminentButton()
                } else if blocker != .locationRestricted {
                    Button("設定を開く") { model.locationPermission.openSettings() }
                        .glassProminentButton()
                }
            }
            .statusCard()
        } else if isPausedAtHome {
            // 自宅で休んでいる間は、上に小さく出す（`homePauseBadge`）。下には何も出さない
            EmptyView()
        } else if coordinator.isRecording && !model.locationPermission.isAlways {
            Button {
                model.locationPermission.requestAlways()
            } label: {
                Text("アプリを閉じても記録を続け、Dynamic Island の位置情報の表示を出さないようにするには、位置情報を「常に」にしてください")
                    .font(.caption)
            }
            .statusCard()
        } else if !coordinator.isRecording && !model.isAutoRecordingEnabled {
            Text("常時記録はオフです（右上の一覧 > 設定 でオンにできます）")
                .font(.footnote)
                .statusCard()
        }
    }
}

private enum AnnotationAnchor {
    case outsideViewport
    case candidate(CGPoint?)
}

private enum AnnotationAnchors {
    case dense([AnnotationAnchor])
    case sparse([Int: AnnotationAnchor])

    subscript(index: Int) -> AnnotationAnchor {
        switch self {
        case .dense(let anchors): anchors[index]
        case .sparse(let anchors): anchors[index] ?? .outsideViewport
        }
    }

    #if DEBUG
    var projectedCount: Int {
        switch self {
        case .dense(let anchors):
            anchors.count { if case .candidate = $0 { true } else { false } }
        case .sparse(let anchors):
            anchors.count
        }
    }
    #endif
}

/// 開始地点の点のまとまり。`id` は代表の曲
private struct DotCluster: Identifiable, Equatable {
    let id: UUID
    let coordinate: GeoPoint
    let color: Color
}

/// 画面上で重なった吹き出しのまとまり。`id` は代表（手前に出す）の曲
private struct BalloonCluster: Identifiable, Equatable {
    let id: UUID
    let coordinate: GeoPoint
    var memberIDs: [UUID]
}

@MainActor @Observable
private final class RouteScrubState {
    var position: Double = 0
}

/// シーク中は移動するピンだけが時間を読み、ほかの吹き出しやルートを更新しない。
private struct RouteScrubAnnotation: MapContent {
    let scrub: RouteScrubState
    let route: PlayRoute
    let color: Color

    @MapContentBuilder var body: some MapContent {
        let position = Int(scrub.position)
        if let point = route.coordinate(atSongMs: position) {
            Annotation(TimeText.songPosition(position), coordinate: point.clCoordinate, anchor: .bottom) {
                ScrubPin(color: color)
            }
        }
    }
}

@MainActor @Observable
private final class RouteAnnotationState {
    struct Value: Equatable {
        let balloons: [BalloonCluster]
        let dots: [DotCluster]
    }

    var value = Value(balloons: [], dots: [])
}

/// カメラ移動で目印が変わるとき、同じルートの線や地図の操作UIまで作り直さない。
private struct RouteAnnotations: MapContent {
    let state: RouteAnnotationState
    let overlaysByID: [UUID: PlayOverlay]
    let selectedID: UUID?

    @MapContentBuilder var body: some MapContent {
        ForEach(state.value.dots) { dot in
            let isSelected = dot.id == selectedID
            Annotation("", coordinate: dot.coordinate.clCoordinate, anchor: .center) {
                StartDot(color: dot.color, isSelected: isSelected)
                    .opacity(selectedID != nil && !isSelected ? 0.4 : 1)
                    .allowsHitTesting(false)
            }
            .annotationTitles(.hidden)
        }
        ForEach(state.value.balloons) { cluster in
            if let overlay = overlaysByID[cluster.id] {
                let isSelected = overlay.id == selectedID
                Annotation(overlay.title, coordinate: cluster.coordinate.clCoordinate, anchor: .bottom) {
                    // Mapの選択に任せると、地図の操作中に選択が外れる。タップは画面座標から判定する。
                    ArtworkBalloon(url: overlay.artworkURL, color: overlay.color, isSelected: isSelected,
                                   count: cluster.memberIDs.count)
                        .opacity(selectedID != nil && !isSelected ? 0.4 : 1)
                        .allowsHitTesting(false)
                        .accessibilityLabel(cluster.memberIDs.count > 1
                                            ? "\(overlay.title) ほか\(cluster.memberIDs.count - 1)曲"
                                            : "\(overlay.title) — \(overlay.artist)")
                }
                .annotationTitles(.hidden)
            }
        }
    }
}

private extension View {
    func statusCard() -> some View {
        padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .glassCard(cornerRadius: 18)
            .padding(.horizontal, 16)
    }
}

/// ルートの開始地点の小さな丸
private struct StartDot: View {
    let color: Color
    let isSelected: Bool

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: isSelected ? 12 : 9, height: isSelected ? 12 : 9)
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .shadow(radius: 1)
    }
}

/// ジャケット画像だけの吹き出し。下の尖りがルート上の曲の真ん中の地点を指す
private struct ArtworkBalloon: View {
    let url: URL?
    let color: Color
    let isSelected: Bool
    /// まとめた曲数。2以上なら右上にバッジを出す
    var count = 1
    @State private var appeared = false

    private var size: CGFloat { isSelected ? 52 : 40 }

    /// 尖りの先から上端までの高さ（=幅）。タップ判定に使う
    static func height(isSelected: Bool) -> CGFloat { (isSelected ? 52 : 40) + 6 + 7 }

    var body: some View {
        VStack(spacing: 0) {
            Artwork(url: url, size: size, placeholderTint: color)
                .padding(3)
                .background(.white, in: RoundedRectangle(cornerRadius: ArtworkStyle.cornerRadius + 3))
            Triangle()
                .fill(.white)
                .frame(width: 12, height: 7)
        }
        .overlay(alignment: .topTrailing) {
            if count > 1 {
                Text("\(count)")
                    .contentTransition(.numericText(value: Double(count)))
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(color, in: Capsule())
                    .overlay(Capsule().stroke(.white, lineWidth: 1.5))
                    .offset(x: 8, y: -8)
            }
        }
        // 影は吹き出し全体を1枚にまとめてから付ける（部品ごとに付けると、吹き出しが多いと描くのが重い）
        .compositingGroup()
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        // 出てくるときは小さい所からふわっと（まとめ直しで入れ替わるときもカクッとしない）
        .scaleEffect(appeared ? 1 : 0.4, anchor: .bottom)
        .opacity(appeared ? 1 : 0)
        .onAppear { withAnimation(.snappy(duration: 0.3)) { appeared = true } }
        .animation(.snappy(duration: 0.3), value: isSelected)
        .animation(.snappy(duration: 0.3), value: count)
        .animation(.snappy(duration: 0.3), value: url)
    }
}

/// ジャケット画像（加工せず角丸だけ付ける。ガイドライン）。
/// 出す大きさに縮めた画像を覚えておく所（`ArtworkCache`）から出す。覚えていればその場で出し（地図の吹き出しを
/// まとめ直して作り直しても、読み直さずちらつかない）、なければ読んでから薄く出す
struct Artwork: View {
    let url: URL?
    var size: CGFloat
    var placeholderTint: Color = .secondary
    /// 小さい表示は4pt、大きい表示は8pt
    var cornerRadius: CGFloat = ArtworkStyle.cornerRadius
    let releasesWhenHidden: Bool
    @Environment(\.displayScale) private var displayScale

    init(url: URL?, size: CGFloat, placeholderTint: Color = .secondary, cornerRadius: CGFloat = ArtworkStyle.cornerRadius,
         releasesWhenHidden: Bool = false) {
        self.url = url
        self.size = size
        self.placeholderTint = placeholderTint
        self.cornerRadius = cornerRadius
        self.releasesWhenHidden = releasesWhenHidden
    }

    var body: some View {
        ArtworkLoadingView(url: url, pixels: ArtworkCache.bucket(forPoints: size, scale: displayScale),
                           animation: .easeOut(duration: 0.2)) { phase in
            if case let .success(image) = phase {
                if releasesWhenHidden {
                    Color.clear
                        .overlay { image.allowsHitTesting(false) }
                        .contentShape(Rectangle())
                        .transition(.opacity)
                } else if let swiftUIImage = image.swiftUIImage {
                    // プレイヤーのガラス効果など、SwiftUI の画像として加工する場所。
                    swiftUIImage.resizable().scaledToFill().transition(.opacity)
                }
            } else if case .empty = phase, url != nil {
                // 読んでいる間はスケルトン（読めなかったときと、ジャケットのない曲は音符の印）
                ArtworkSkeleton(base: placeholderTint.opacity(0.18))
                    .transition(.opacity)
            } else {
                placeholderTint.opacity(0.25)
                    .overlay(Image(systemName: "music.note").foregroundStyle(placeholderTint))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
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

private extension View {
    /// 上端のぼかしをマップアプリと同じ、下に向かってなめらかに消えるぼかしにする
    func mapsLikeTopEdge() -> some View {
        // 横向きでは左右に Dynamic Island の分の安全領域があるので、画面の端までぼかす
        overlay(alignment: .top) { TopEdgeBlur().ignoresSafeArea(edges: .horizontal) }
    }

}

/// 地図のカメラの高さの入れ物（見張られないので、変えても画面を描き直さない）
/// 詳細シートの上端（画面全体の座標）。シートの出入り・引き下げの間は毎フレーム変わる
@MainActor
@Observable
final class SheetTracker {
    var top: CGFloat?
}

/// シートの上端を毎フレーム追いかける下のバー。毎フレーム描き直すのはこの中だけ
private struct SheetFollowingBar<Content: View>: View {
    let tracker: SheetTracker
    let screenBottom: CGFloat
    let bottomSafeArea: CGFloat
    let sheetHeight: CGFloat
    let gap: CGFloat
    /// 縮み具合（0=バー、1=丸）から中身を作る
    @ViewBuilder let content: (CGFloat) -> Content
    let onBarHeight: (CGFloat) -> Void

    var body: some View {
        // シートが画面の下を覆っている高さ。シートがなければ0
        let coverage = tracker.top.map { max(0, screenBottom - $0) } ?? 0
        // シートが上がりきるまでの割合で縮め、引き下げにもついていく
        let compactness = sheetHeight > 0 ? min(1, max(0, (coverage - bottomSafeArea) / sheetHeight)) : 0
        content(compactness)
            .padding(.bottom, max(8, coverage - bottomSafeArea + gap))
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: onBarHeight)
    }
}

private final class CameraBox {
    weak var mapView: MKMapView?
    var annotationCandidates = MapAnnotationIndex.SelectionCache()
    #if DEBUG
    var lastAnnotationProfile: String?
    #endif
    var distance: Double = 1000
    /// 今の地図のカメラ（記録閲覧モードを終えたときに、始める前の見え方に戻すのに使う）
    var mapCamera: MapCamera?
    /// アプリがカメラを動かしている間の終わりの時刻（その間は吹き出しのまとめ直しを毎フレームしない）
    var programmaticMoveUntil: CFTimeInterval = 0
    /// 最後に線と吹き出しの範囲を確認した時刻
    var lastCameraUpdateAt: CFTimeInterval = 0
    var lastPinchAt: CFTimeInterval = -.infinity

    @MainActor func annotationViewport(padding: CGFloat) -> MapAnnotationViewport? {
        // 傾いた地図では、画面の範囲と平面の地図座標との対応を四隅だけで決めない。
        guard let map = mapView, map.window != nil, map.camera.pitch == 0 else { return nil }
        return MapAnnotationViewport(screen: map.bounds, visibleMapWidth: map.visibleMapRect.width, padding: padding,
                                     coordinateAt: { map.convert($0, toCoordinateFrom: map) },
                                     pointAt: { map.convert($0, toPointTo: map) })
    }
}

private struct NearbySearchRequest: Equatable, Sendable {
    let id = UUID()
    let point: GeoPoint
    let radius: Double
}

private struct NearbySearchKey: Equatable {
    let request: NearbySearchRequest
    let version: Int
    let deletions: Int
}

extension View {
    /// ツールバーの背景を出さない。iOS 27 では古い指定（toolbarBackground）が効かず、不透明な帯が出る
    /// （地図の画面・プレイリストのページ）
    @ViewBuilder
    func hiddenNavigationBarBackground() -> some View {
        if #available(iOS 18.0, *) {
            toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        } else {
            toolbarBackground(.hidden, for: .navigationBar)
        }
    }
}
