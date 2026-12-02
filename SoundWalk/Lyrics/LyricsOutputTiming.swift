import AVFoundation
import Observation
import SoundWalkCore

/// 歌詞の描画では最後に測った補正値だけを使う。オーディオの問い合わせは描画スレッドから分ける。
@MainActor @Observable
final class LyricsOutputTiming {
    static let shared = LyricsOutputTiming()

    private(set) var milliseconds = 0
    private(set) var routeRevision: UInt64 = 0
    @ObservationIgnored private var validUntil: ContinuousClock.Instant?
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    private let queue = DispatchQueue(label: "soundwalk.lyrics.output-timing", qos: .userInitiated)

    private init() {
        let center = NotificationCenter.default
        observers = AudioOutputChanges.notifications.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.invalidate() }
            }
        }
    }

    /// 画面に歌詞があるときだけ、既存の歌詞更新から呼ぶ。
    func refreshIfNeeded() {
        guard !isReading, validUntil.map({ .now >= $0 }) ?? true else { return }
        let revision = routeRevision
        isReading = true
        queue.async { [weak self] in
            let sample = Self.read()
            Task { @MainActor in
                guard let self else { return }
                self.isReading = false
                // 読んでいる間に出力が変わったら、その値は使わない。
                guard self.routeRevision == revision else {
                    self.refreshIfNeeded()
                    return
                }
                if self.milliseconds != sample.milliseconds { self.milliseconds = sample.milliseconds }
                self.validUntil = .now + sample.validFor
            }
        }
    }

    func invalidate() {
        validUntil = nil
        routeRevision &+= 1
    }

    private nonisolated static func read() -> (milliseconds: Int, validFor: Duration) {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        if outputs.contains(where: { [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType) }) {
            // MusicKit の Bluetooth 再生位置はすでに補正されている。
            return (0, .seconds(30))
        }
        let seconds = session.outputLatency
        let local = !outputs.isEmpty && outputs.allSatisfy {
            [.builtInSpeaker, .builtInReceiver, .headphones, .lineOut].contains($0.portType)
        }
        let milliseconds = LyricTiming.outputDelayMs(reportedSeconds: seconds, isBluetooth: false)
        // ローカル出力の安定した値は長く使う。準備中や外部出力では短めに読み直す。
        return (milliseconds, .seconds(local && milliseconds > 0 ? 30 : 2))
    }
}
