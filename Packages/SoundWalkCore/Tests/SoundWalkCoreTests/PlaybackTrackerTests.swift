import XCTest
@testable import SoundWalkCore

private func track(_ id: String, _ seconds: Int) -> PlayerSimulator.Item {
    .track(TrackInfo(id: id, title: id, artist: "artist", durationMs: seconds * 1000))
}

private let A = track("A", 180)
private let B = track("B", 200)
private let C = track("C", 150)

final class PlaybackTrackerTests: XCTestCase {

    // MARK: 記録されるケース

    func testCompletesTracksPlayedStraightThrough() {
        let events = simulate(queue: [A, B, C], until: 600)
        XCTAssertEqual(outcomes(events), [.completed("A"), .completed("B"), .completed("C")])
        assertRunsAreContiguous(events)
    }

    func testPauseIsAllowedAndSplitsRuns() throws {
        let events = simulate(queue: [A, B], actions: [(40, .pause), (100, .resume)], until: 500)
        XCTAssertEqual(outcomes(events), [.completed("A"), .completed("B")])
        let play = try XCTUnwrap(completedPlays(events).first)
        XCTAssertEqual(play.runs.count, 2)
        // 一時停止位置の誤差はポーリング間隔程度に収まる
        XCTAssertEqual(Double(play.runs[0].songEndMs), 40_000, accuracy: 6_000)
        assertRunsAreContiguous(events)
    }

    func testShortPauseBetweenPolls() {
        let events = simulate(queue: [A, B], actions: [(60, .pause), (63, .resume)], until: 500)
        XCTAssertEqual(outcomes(events), [.completed("A"), .completed("B")])
    }

    func testCrossfadeStillCountsAsCompleted() {
        let events = simulate(queue: [A, B, C], until: 600, crossfade: 8)
        XCTAssertEqual(outcomes(events), [.completed("A"), .completed("B"), .completed("C")])
        assertRunsAreContiguous(events)
    }

    func testRepeatOneRecordsEachCompletedLoop() {
        let events = simulate(queue: [A], until: 560, repeatOne: true)
        XCTAssertEqual(outcomes(events), [.completed("A"), .completed("A"), .completed("A"),
                                          .discarded("A", .recordingStopped)])
    }

    func testLastTrackOfPlaylistIsRecordedWhenPlaybackStops() {
        let events = simulate(queue: [A], until: 400)
        XCTAssertEqual(outcomes(events), [.completed("A")])
    }

    func testPodcastBetweenTracks() {
        let events = simulate(queue: [A, .other("episode", seconds: 60), B], until: 700)
        XCTAssertEqual(outcomes(events), [.completed("A"), .completed("B")])
    }

    func testContinuousPlaybackSurvivesNetworkGap() {
        let events = simulate(queue: [A, B], until: 500, gaps: [40...120])
        XCTAssertEqual(outcomes(events), [.completed("A"), .completed("B")])
    }

    // MARK: 破棄されるケース

    func testSeekForwardDiscards() {
        let events = simulate(queue: [A, B], actions: [(60, .seek(to: 120))], until: 500)
        XCTAssertEqual(outcomes(events), [.discarded("A", .seekedForward), .completed("B")])
    }

    func testSeekBackwardDiscards() {
        let events = simulate(queue: [A, B], actions: [(90, .seek(to: 30))], until: 500)
        XCTAssertEqual(outcomes(events), [.discarded("A", .seekedBackward), .completed("B")])
    }

    func testSeekWhilePausedDiscards() {
        let events = simulate(queue: [A, B], actions: [(40, .pause), (60, .seek(to: 100)), (80, .resume)],
                              until: 500)
        XCTAssertEqual(outcomes(events).first, .discarded("A", .seekedForward))
    }

    func testSkipDiscards() {
        let events = simulate(queue: [A, B, C], actions: [(70, .skip)], until: 500)
        XCTAssertEqual(outcomes(events), [.discarded("A", .skipped), .completed("B"), .completed("C")])
    }

    func testSkipWithCrossfadeEnabledDiscards() {
        let events = simulate(queue: [A, B], actions: [(60, .skip)], until: 500, crossfade: 8)
        XCTAssertEqual(outcomes(events).first, .discarded("A", .skipped))
    }

    func testSkipToPodcastDiscards() {
        let events = simulate(queue: [A, .other("episode", seconds: 60), B], actions: [(60, .skip)], until: 700)
        XCTAssertEqual(outcomes(events).first, .discarded("A", .skipped))
    }

    func testPausedNearEndThenSkippedDiscards() {
        let events = simulate(queue: [A, B, C], actions: [(170, .pause), (300, .skip)], until: 800)
        XCTAssertEqual(outcomes(events).first, .discarded("A", .skipped))
    }

    func testRestartFromZeroDiscardsOldPlayAndRecordsNewOne() {
        let events = simulate(queue: [A, B], actions: [(90, .seek(to: 0))], until: 600)
        XCTAssertEqual(outcomes(events), [.discarded("A", .restarted), .completed("A"), .completed("B")])
    }

    func testTrackAlreadyPlayingWhenRecordingStartsIsIneligible() {
        let events = simulate(queue: [A, B], until: 500, recordingStart: 50)
        XCTAssertEqual(outcomes(events), [.completed("B")])
        XCTAssertTrue(events.contains {
            if case .started(_, let t, false, _) = $0 { return t.id == "A" }
            return false
        })
    }

    func testPauseHiddenByNetworkGapIsUnverifiable() {
        let events = simulate(queue: [A, B], actions: [(50, .pause), (70, .resume)], until: 500,
                              gaps: [40...120])
        XCTAssertEqual(outcomes(events).first, .discarded("A", .unverifiableGap))
    }

    func testStoppingRecordingMidTrackDiscards() {
        let events = simulate(queue: [A, B], until: 100)
        XCTAssertEqual(outcomes(events), [.discarded("A", .recordingStopped)])
    }

    // MARK: 不変条件

    /// ランダムな操作列でも「記録対象として始まった再生には終端イベントがちょうど1つ」「ランが連続」を保つ
    func testInvariantsUnderRandomActions() {
        for seed in 0..<200 as Range<UInt64> {
            var rng = SeededRandom(seed: seed)
            var actions: [(TimeInterval, PlayerSimulator.Action)] = []
            for _ in 0..<Int.random(in: 0...6, using: &rng) {
                let t = Double.random(in: 0...900, using: &rng)
                let action: PlayerSimulator.Action
                switch Int.random(in: 0..<4, using: &rng) {
                case 0: action = .pause
                case 1: action = .resume
                case 2: action = .skip
                default: action = .seek(to: Double.random(in: 0...140, using: &rng))
                }
                actions.append((t, action))
            }
            let gapStart = 300.0
            let gaps: [ClosedRange<TimeInterval>] = Bool.random(using: &rng)
                ? [gapStart...(gapStart + Double.random(in: 0...60, using: &rng))] : []
            let events = simulate(queue: [A, B, C, .other("x", seconds: 60), A, B], actions: actions,
                                  until: 1200, crossfade: Bool.random(using: &rng) ? 5 : 0,
                                  gaps: gaps, seed: seed)

            let started = events.compactMap { e -> UUID? in
                if case .started(let id, _, true, _) = e { return id }
                return nil
            }
            let terminal = events.compactMap { e -> UUID? in
                switch e {
                case .completed(let p): return p.playID
                case .discarded(let id, _, let reason, _):
                    XCTAssertNotEqual(reason, .inconsistent, "seed \(seed)")
                    return id
                case .started: return nil
                }
            }
            XCTAssertEqual(Set(started), Set(terminal), "seed \(seed)")
            XCTAssertEqual(terminal.count, Set(terminal).count, "seed \(seed)")
            assertRunsAreContiguous(events)
        }
    }

    // MARK: helpers

    private func completedPlays(_ events: [TrackerEvent]) -> [CompletedPlay] {
        events.compactMap { if case .completed(let p) = $0 { return p } else { return nil } }
    }

    private func assertRunsAreContiguous(_ events: [TrackerEvent], file: StaticString = #filePath,
                                         line: UInt = #line) {
        for play in completedPlays(events) {
            XCTAssertEqual(play.runs.first?.songStartMs, 0, file: file, line: line)
            XCTAssertEqual(play.runs.last?.songEndMs, play.track.durationMs, file: file, line: line)
            for (a, b) in zip(play.runs, play.runs.dropFirst()) {
                XCTAssertEqual(a.songEndMs, b.songStartMs, file: file, line: line)
                XCTAssertGreaterThanOrEqual(b.wallStart.timeIntervalSince(a.wallEnd), -0.01,
                                            file: file, line: line)
            }
        }
    }
}

final class CompletedPlayTests: XCTestCase {
    func testWallTimeMapsSongPositionAcrossPause() {
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        let play = CompletedPlay(
            playID: UUID(),
            track: TrackInfo(id: "A", title: "A", artist: "x", durationMs: 100_000),
            runs: [
                PlayRun(songStartMs: 0, songEndMs: 40_000, wallStart: t0, wallEnd: t0 + 40),
                PlayRun(songStartMs: 40_000, songEndMs: 100_000, wallStart: t0 + 100, wallEnd: t0 + 160),
            ])
        XCTAssertEqual(play.wallTime(atSongMs: 20_000), t0 + 20)
        XCTAssertEqual(play.wallTime(atSongMs: 40_000), t0 + 40)   // 一時停止した瞬間
        XCTAssertEqual(play.wallTime(atSongMs: 50_000), t0 + 110)
        XCTAssertEqual(play.wallTime(atSongMs: 999_999), t0 + 160)
    }
}
