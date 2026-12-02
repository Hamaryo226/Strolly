import Foundation

/// 推薦曲から始めた連続再生。キューの曲順を保ったまま、残りが少なくなったら補充する。
@MainActor
public final class RecommendationContinuation {
    public nonisolated static let refillThreshold = 2

    public struct Context: Equatable, Sendable {
        public let session: UInt64
        public let revision: UInt64
        public let entryID: String
        public let queuedIDs: Set<String>
        public let remaining: Int
        public init(session: UInt64, revision: UInt64, entryID: String, queuedIDs: Set<String>, remaining: Int) {
            self.session = session; self.revision = revision; self.entryID = entryID
            self.queuedIDs = queuedIDs; self.remaining = remaining
        }

        fileprivate func canUseSelection(from original: Context) -> Bool {
            session == original.session && revision == original.revision && remaining <= RecommendationContinuation.refillThreshold
                && queuedIDs == original.queuedIDs
        }
    }
    private var ticket: UUID?
    private var pendingStart: (seedID: String, session: UInt64)?
    private var session: UInt64?
    private var seedID: String?
    private var seen = Set<String>()
    private var checked: Context?
    private var selecting: Context?
    private var checkAfterAppend = false
    private var task: Task<Void, Never>?
    private var job: UUID?
    public var isPreparing: Bool { ticket != nil && seedID == nil }
    public var isWaitingForQueue: Bool { pendingStart != nil }
    public var isActive: Bool { seedID != nil }

    public init() {}
    @discardableResult public func prepare() -> UUID {
        cancel()
        let ticket = UUID(); self.ticket = ticket
        return ticket
    }
    @discardableResult public func start(ticket: UUID, seedID: String, session: UInt64) -> Bool {
        guard self.ticket == ticket else { return false }
        pendingStart = nil
        self.seedID = seedID; self.session = session; seen = [seedID]
        return true
    }

    public func waitForQueue(ticket: UUID, seedID: String, session: UInt64) -> Bool {
        guard self.ticket == ticket, isPreparing, pendingStart == nil else { return false }
        pendingStart = (seedID, session)
        return true
    }

    /// 確定済みのキューから、依頼したセッションと曲が揃った通知だけを受け取る。
    public func activateWhenReady(session: UInt64, currentSongID: String?,
                                  context: @autoclosure () -> Context?) -> Context? {
        guard let pendingStart, let ticket else { return nil }
        guard session == pendingStart.session else { cancel(ticket: ticket); return nil }
        guard currentSongID == pendingStart.seedID, let context = context(),
              context.session == session else { return nil }
        start(ticket: ticket, seedID: pendingStart.seedID, session: session)
        return context
    }

    public func cancel(ticket: UUID? = nil) {
        if let ticket, ticket != self.ticket { return }
        cancelSelection()
        self.ticket = nil; pendingStart = nil; session = nil; seedID = nil; checked = nil; seen = []
    }

    public func queueDidChange(session: UInt64, context: @autoclosure () -> Context?) {
        guard isActive else { return }
        guard session == self.session else { cancel(); return }
        guard let selecting, context()?.canUseSelection(from: selecting) != true else { return }
        cancelSelection()
        checked = nil
    }

    private func cancelSelection() {
        task?.cancel()
        task = nil
        job = nil
        selecting = nil
        checkAfterAppend = false
    }

    public func consider(_ context: Context,
                         current: @escaping @MainActor () -> Context?,
                         select: @escaping @MainActor (String, Set<String>) async -> [String],
                         append: @escaping @MainActor ([String], Context) async -> Bool) {
        queueDidChange(session: context.session, context: context)
        guard let seedID, context.remaining <= Self.refillThreshold, checked != context else { return }
        if task != nil {
            if selecting == nil { checkAfterAppend = true }
            return
        }
        checked = context
        selecting = context
        let request = ticket, job = UUID()
        self.job = job
        let excluded = context.queuedIDs.union(seen)
        task = Task { [weak self] in
            let result = await select(seedID, excluded)
            guard let self else { return }
            var attemptedAppend: Context?
            defer {
                if self.job == job {
                    self.task = nil
                    self.job = nil
                    self.selecting = nil
                    let shouldCheck = self.checkAfterAppend
                    self.checkAfterAppend = false
                    if shouldCheck, let latest = current(), latest != attemptedAppend {
                        self.consider(latest, current: current, select: select, append: append)
                    }
                }
            }
            guard !Task.isCancelled, self.ticket == request, self.job == job else { return }
            guard let latest = current(), latest.canUseSelection(from: context) else {
                // 一時的に読めないキューは、同じ内容に復帰した通知でも選曲できるようにする。
                self.checked = nil
                return
            }
            self.checked = latest
            var used = excluded
            let ids = result.filter { used.insert($0).inserted }
            guard !ids.isEmpty else { return }
            self.selecting = nil
            attemptedAppend = latest
            let added = await append(ids, latest)
            guard self.ticket == request else { return }
            if added {
                self.seen.formUnion(ids)
            } else if self.job == job {
                // 挿入できなかった時は、次のキュー通知で再試行できる状態に戻す。
                self.checked = nil
            }
        }
    }
    /// 検証時に進行中の選曲だけを待つ。通常はキューの変更通知でconsiderを呼ぶ。
    public func waitForSelection() async { await task?.value }
}
