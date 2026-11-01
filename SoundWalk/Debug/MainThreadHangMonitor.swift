import Foundation
import UIKit

/// メインスレッドが止まった時間を、開発用のログ（`AppEventLog`）に残す。
/// 別のスレッドから1秒ごとにメインスレッドへ合図を送り、返ってくるまでに1秒より長くかかったら「hang」として残す
/// （止まっている間は書けないので、動き出したときに書く）。画面が固まったときの手がかりにする。
/// アプリが裏にいる間（iOS に止められている間）は測らない。合図を送ってから返るまでに前面・裏が切り替わったものも数えない
enum MainThreadHangMonitor {
    private static let threshold: TimeInterval = 1
    private static let lock = NSLock()
    /// 前面にいるか・前面と裏が切り替わった回数（メインスレッドで書き、見張りのスレッドで読む）
    nonisolated(unsafe) private static var isActive = false
    nonisolated(unsafe) private static var generation = 0

    static func start() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            setActive(true)
        }
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            setActive(false)
        }
        let thread = Thread {
            while true {
                Thread.sleep(forTimeInterval: 1)
                let (active, sentGeneration) = state()
                guard active else { continue }
                let sent = Date()
                let semaphore = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { semaphore.signal() }
                semaphore.wait()
                let waited = Date().timeIntervalSince(sent)
                let (stillActive, generation) = state()
                guard waited > threshold, stillActive, generation == sentGeneration else { continue }
                DispatchQueue.main.async {
                    AppEventLog.record("hang", "ms=\(Int(waited * 1000))")
                }
            }
        }
        thread.name = "MainThreadHangMonitor"
        thread.qualityOfService = .utility
        thread.start()
    }

    private static func setActive(_ active: Bool) {
        lock.lock()
        isActive = active
        generation += 1
        lock.unlock()
    }

    private static func state() -> (Bool, Int) {
        lock.lock()
        defer { lock.unlock() }
        return (isActive, generation)
    }
}
