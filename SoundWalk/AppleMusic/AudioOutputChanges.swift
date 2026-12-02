import AVFAudio
import os
import UIKit

enum AudioOutputChanges {
    static var notifications: [Notification.Name] {
        var names = [AVAudioSession.routeChangeNotification, AVAudioSession.mediaServicesWereResetNotification,
                     UIApplication.didBecomeActiveNotification]
        if #available(iOS 27.0, *) { names.append(AVAudioSession.didBecomeActiveNotification) }
        return names
    }

    /// 表示中だけ監視する。立て続けに通知された場合は、最新の出力を一度確認する。
    @MainActor
    static func observe(in center: NotificationCenter = .default, refresh: () -> Void) async {
        guard !Task.isCancelled else { return }
        let (updates, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let pending = OSAllocatedUnfairLock(initialState: true)
        continuation.yield(())
        let observers = notifications.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { _ in
                let needsRefresh = pending.withLock { pending in
                    guard !pending else { return false }
                    pending = true
                    return true
                }
                if needsRefresh { continuation.yield(()) }
            }
        }
        defer {
            observers.forEach(center.removeObserver)
            continuation.finish()
        }
        for await _ in updates {
            guard !Task.isCancelled else { return }
            // 読み取り中に届いた通知は、次の読み取りに回す。
            pending.withLock { $0 = false }
            refresh()
        }
    }
}
