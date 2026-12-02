import MusicKit
import SoundWalkCore
import SwiftUI
import UIKit

/// 表示用の読み取り。位置記録や再生キューを変更せず、ミニ表示と展開表示の初期状態を揃える。
@MainActor
enum PlaybackDisplaySnapshot {
    static func current() -> PlaybackSnapshot? {
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled && MusicWorkspaceDemo.emptyPlayer {
            return PlaybackSnapshot(observedAt: .now, content: nil)
        }
        if DemoSettings.isPlaybackEnabled { return DemoPlayer.shared.snapshot() }
        #endif
        if let preview = PhotoVideoPreview.recordingSnapshot(at: .now) { return preview }
        guard AppleMusicCatalog.isAuthorized, let track = AppleMusicCatalog.shared.cachedTrackPreview() else { return nil }
        let now = Date()
        let position = AppleMusicCatalog.shared.displaySample(for: track.id)
        let progress = position?.position(at: now) ?? 0
        return PlaybackSnapshot(observedAt: now, content: .track(track),
                                progressMs: track.durationMs > 0 ? min(progress, track.durationMs) : progress,
                                isPlaying: position?.isPlaying ?? AppleMusicPlayback.shared.displayIsPlaying)
    }
}

/// 全タブ共通のミニプレイヤー。縮小時はジャケットから再生操作を広げる。
struct MusicMiniPlayer: View {
    let onTap: (CGRect) -> Void
    let onLayout: (CGRect) -> Void
    let showsNextTrack: Bool
    let onShowControls: (() -> Void)?
    let quickActions: Binding<MiniPlayerQuickActionsSession?>?
    @Environment(AppModel.self) private var model
    let isInline: Bool
    @Environment(\.scenePhase) private var scene
    @Environment(\.isAppPageActive) private var pageIsActive
    @Environment(\.isExpandedPlayerPresented) private var expanded
    @Environment(\.reducesMotion) private var reduceMotion
    fileprivate struct DisplayPlayback: Equatable {
        let track: TrackInfo
        let isPlaying: Bool
    }

    @MainActor
    final class PlaybackState: ObservableObject {
        @Published fileprivate private(set) var current: DisplayPlayback?

        init() { current = Self.value(from: PlaybackDisplaySnapshot.current()) }

        func update(_ snapshot: PlaybackSnapshot?) {
            let next = Self.value(from: snapshot)
            if next != current { current = next }
        }

        private static func value(from snapshot: PlaybackSnapshot?) -> DisplayPlayback? {
            guard let snapshot, let track = snapshot.track else { return nil }
            return DisplayPlayback(track: track, isPlaying: snapshot.isPlaying)
        }
    }

    private enum Observation: Equatable { case demo, catalog, unauthorized }

    // 枠の変化は拡大アニメーションの間にも届く。タップの起点にだけ使うため、再描画を起こさない。
    private final class ArtworkOrigin { var frame: CGRect = .zero }
    @State private var origin = ArtworkOrigin()
    // 同じ表示がタブやガラスのアニメーションで作り直されても、初期状態は一度だけ読む。
    @StateObject private var playback: PlaybackState

    private var now: DisplayPlayback? {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return playback.current }
        #endif
        if let recoverable = AppleMusicPlayback.shared.recoverableNowPlaying {
            return DisplayPlayback(track: recoverable.track, isPlaying: false)
        }
        if model.coordinator.isRecording {
            return model.coordinator.nowPlaying.map { DisplayPlayback(track: $0.track, isPlaying: $0.isPlaying) }
        }
        return playback.current
    }
    private var needsQueueRestore: Bool {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return false }
        #endif
        return AppleMusicPlayback.shared.queue.recoverable != nil
    }
    private var visible: Bool { scene == .active && pageIsActive && !expanded }
    private var observation: Observation? {
        guard visible else { return nil }
        #if DEBUG
        if model.isDemoPlayback || DemoSettings.isAppearanceDemo { return .demo }
        #endif
        // 記録中は既存の取得結果を使う。
        guard !model.coordinator.isRecording else { return nil }
        return model.musicAccessStatus == .authorized ? .catalog : .unauthorized
    }
    private var isCollapsed: Bool { onShowControls != nil }
    private func canShowQuickActions(for current: DisplayPlayback?, needsQueueRestore: Bool) -> Bool {
        visible && isCollapsed && quickActions != nil && current != nil && !needsQueueRestore
    }
    private var controlsTransition: AnyTransition {
        guard isInline else { return .opacity }
        guard !reduceMotion else { return .identity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: 8)).animation(.easeOut(duration: 0.16).delay(0.13)),
            removal: .opacity.animation(.easeOut(duration: 0.10))
        )
    }

    init(isInline: Bool = false, onTap: @escaping (CGRect) -> Void,
         onLayout: @escaping (CGRect) -> Void = { _ in },
         showsNextTrack: Bool = true, onShowControls: (() -> Void)? = nil,
         quickActions: Binding<MiniPlayerQuickActionsSession?>? = nil, playback: PlaybackState? = nil) {
        self.isInline = isInline
        self.onTap = onTap
        self.onLayout = onLayout
        self.showsNextTrack = showsNextTrack
        self.onShowControls = onShowControls
        self.quickActions = quickActions
        _playback = StateObject(wrappedValue: playback ?? PlaybackState())
    }

    var body: some View {
        let current = now
        let needsQueueRestore = needsQueueRestore
        let hasQuickActions = canShowQuickActions(for: current, needsQueueRestore: needsQueueRestore)
        let observation = observation
        HStack(spacing: isInline ? 2 : 12) {
            artworkButton(for: current, hasQuickActions: hasQuickActions)
                .overlay {
                    if hasQuickActions {
                        MiniPlayerQuickActionsPress(onTap: activateArtwork, onPress: handleQuickPress)
                    }
                }
            if !isCollapsed, let current {
                let playing = model.shownPlaying(trackID: current.track.id, fallback: current.isPlaying)
                Button {
                    send(playing ? .pause : .play)
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(isInline ? AppleMusicBrandColor.pink : Color.primary)
                        .frame(width: 36, height: 36)
                        .background(AppleMusicBrandColor.pink.opacity(isInline ? 0.13 : 0), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(playing ? "一時停止" : "再生")
                .accessibilityIdentifier(playing ? "tabs.miniPlayer.pause" : "tabs.miniPlayer.play")
                .transition(controlsTransition)
                if showsNextTrack && !needsQueueRestore {
                    Button {
                        send(.next)
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("次の曲")
                    .accessibilityIdentifier("tabs.miniPlayer.next")
                    .transition(controlsTransition)
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, isCollapsed ? 0 : 14)
        .padding(.trailing, isCollapsed ? 0 : 8)
        .frame(maxHeight: .infinity)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if !frame.isEmpty { origin.frame = frame; onLayout(frame) }
        }
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: current?.track.id)
        .accessibilityElement(children: .contain)
        .onChange(of: current?.track.id) { _, trackID in
            if let session = quickActions?.wrappedValue, session.trackID != trackID {
                quickActions?.wrappedValue = nil
            }
        }
        .onChange(of: visible) { _, visible in
            if !visible { quickActions?.wrappedValue = nil }
        }
        .task(id: observation) {
            if let observation { await observePlayback(observation) }
        }
    }

    private func activateArtwork() {
        if let onShowControls { onShowControls() }
        else { onTap(origin.frame) }
    }

    private func artworkButton(for current: DisplayPlayback?, hasQuickActions: Bool) -> some View {
        Button(action: activateArtwork) {
            HStack(spacing: isInline ? 10 : 12) {
                Artwork(url: current?.track.artworkURL, size: isInline ? 40 : 36,
                        cornerRadius: isInline ? 10 : 6)
                    .id(current?.track.id)
                    .transition(.blurReplace)
                if !isCollapsed {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(current?.track.title ?? "再生停止中")
                            .font(.subheadline.weight(.semibold))
                        if let artist = current?.track.artist {
                            Text(artist)
                                .font(isInline ? .caption : .footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(controlsTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isCollapsed ? .center : .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(current.map { "\($0.track.title)、\($0.track.artist)" } ?? "再生停止中")
        .accessibilityHint(isCollapsed ? "再生コントロールを表示" : "プレイヤーを開く")
        .accessibilityActions {
            if hasQuickActions {
                Button("再生メニューを開く") { showQuickActions(contact: nil) }
            }
        }
        .accessibilityIdentifier("tabs.miniPlayer.expand")
        .accessibilityHidden(quickActions?.wrappedValue != nil)
    }

    private func showQuickActions(contact: MiniPlayerQuickActionsSession.Contact?) {
        let current = now
        guard canShowQuickActions(for: current, needsQueueRestore: needsQueueRestore),
              let trackID = current?.track.id, let quickActions,
              quickActions.wrappedValue == nil, !origin.frame.isEmpty else { return }
        quickActions.wrappedValue = MiniPlayerQuickActionsSession(trackID: trackID, source: origin.frame, contact: contact)
    }

    private func handleQuickPress(_ state: UIGestureRecognizer.State, at point: CGPoint) {
        if state == .began {
            showQuickActions(contact: .held(point))
            return
        }

        guard let quickActions, let session = quickActions.wrappedValue, case .held = session.contact else { return }
        let current = now
        guard canShowQuickActions(for: current, needsQueueRestore: needsQueueRestore), session.trackID == current?.track.id else {
            quickActions.wrappedValue = nil
            return
        }
        switch state {
        case .changed: session.contact = .held(point)
        case .ended: session.contact = .released(point)
        case .cancelled, .failed: quickActions.wrappedValue = nil
        default: break
        }
    }

    private func observePlayback(_ source: Observation) async {
        guard !Task.isCancelled else { return }
        if source == .unauthorized {
            playback.update(nil)
            return
        }
        while !Task.isCancelled {
            #if DEBUG
            if source == .demo {
                playback.update(PlaybackDisplaySnapshot.current())
                try? await Task.sleep(for: .milliseconds(250))
                continue
            }
            #endif
            guard !model.coordinator.isRecording, AppleMusicCatalog.isAuthorized else {
                playback.update(nil)
                return
            }
            let snapshot = AppleMusicCatalog.shared.snapshot()
            guard !Task.isCancelled else { return }
            playback.update(snapshot)
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func send(_ command: PlayerCommand) {
        model.queuePlayerCommand(command)
    }
}
