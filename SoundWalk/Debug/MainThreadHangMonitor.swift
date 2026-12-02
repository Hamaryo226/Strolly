import Foundation
import UIKit

/// メインスレッドが止まった時間を、開発用のログ（`AppEventLog`）に残す。
/// 前面にいる間だけ、メインスレッドに1秒ごとに合図を送り、応答に1秒以上かかったら記録する。
@MainActor
enum MainThreadHangMonitor {
    private static var observing = false
    private static var timer: DispatchSourceTimer?
    private static var generation = 0

    static func start() {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { resume() }
        }
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { pause() }
        }
        if UIApplication.shared.applicationState == .active { resume() }
    }

    private static func resume() {
        guard timer == nil else { return }
        let activeGeneration = generation
        let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        source.setEventHandler {
            let sentAt = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.main.async {
                guard generation == activeGeneration, let timer else { return }
                let elapsed = DispatchTime.now().uptimeNanoseconds - sentAt
                if elapsed > 1_000_000_000 { AppEventLog.record("hang", "ms=\(elapsed / 1_000_000)") }
                // 応答の後にタイマーを掛け直し、応答待ちの合図を重ねない。
                timer.schedule(deadline: .now() + .seconds(1), leeway: .milliseconds(100))
            }
        }
        timer = source
        source.schedule(deadline: .now() + .seconds(1), leeway: .milliseconds(100))
        source.activate()
    }

    private static func pause() {
        generation &+= 1
        timer?.cancel()
        timer = nil
    }
}
