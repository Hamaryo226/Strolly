import Foundation
import SoundWalkCore
import SwiftData

/// Reads and prepares a correction away from the screen. The queue still validates and saves it in order.
struct RouteMatchingWork: Sendable {
    enum SaveResult: Sendable {
        case unchanged, stale
        case corrected(distanceChanged: Bool, railsUnavailable: Bool)
    }

    struct Revision: Equatable, Sendable {
        let processedAt: Date?
        let roadMatchedAt: Date?
        let startedAt: Date?
        let endedAt: Date?
        let roadMatchRaw: String?

        init(_ play: TrackPlayRecord) {
            processedAt = play.processedAt
            roadMatchedAt = play.roadMatchedAt
            startedAt = play.startedAt
            endedAt = play.endedAt
            roadMatchRaw = play.roadMatchRaw
        }
    }

    struct RouteUpdate: Sendable {
        let data: Data?
        let distance: Double
        let bounds: (southWest: GeoPoint, northEast: GeoPoint)?

        init(_ route: PlayRoute, data: Data?) {
            self.data = data
            distance = route.distanceMeters
            bounds = data == nil ? nil : route.bounds
        }
    }

    struct Correction: Sendable {
        let originalData: Data?
        let route: RouteUpdate?
        let status: RoadMatchStatus
        let railStretchCount: Int
        let railsUnavailable: Bool
    }

    let revision: Revision
    let motionData: Data?
    /// nil when an already-corrected route only needs its rail check marked as done.
    let correction: Correction?

    /// Checking the stored revision and writing the correction can both wait on the store.
    func save(recordID: PersistentIdentifier, in container: ModelContainer) -> SaveResult {
        guard !Task.isCancelled else { return .unchanged }
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.persistentModelID == recordID })
        descriptor.fetchLimit = 1
        guard let play = try? context.fetch(descriptor).first, play.status == .processed else { return .unchanged }
        guard Revision(play) == revision else { return .stale }
        if play.motionData == nil, let motionData { play.motionData = motionData }
        var result = SaveResult.unchanged
        if let correction {
            if play.rawRouteData == nil { play.rawRouteData = correction.originalData }
            let hasCurrentBounds = play.routeBoundsSource == play.routeBoundsRevision
            let previousDistance = play.distanceMeters
            play.roadMatchedAt = Date()
            if hasCurrentBounds { play.routeBoundsSource = play.routeBoundsRevision }
            if let route = correction.route {
                play.storeRoute(route.data, distance: route.distance, bounds: route.bounds)
            }
            play.roadMatch = correction.status
            play.railStretchCount = correction.railStretchCount
            play.railChecked = !correction.railsUnavailable
            result = .corrected(distanceChanged: previousDistance != play.distanceMeters,
                                railsUnavailable: correction.railsUnavailable)
        } else {
            play.railChecked = true
        }
        guard !Task.isCancelled else { return .unchanged }
        do {
            try context.save()
            return result
        } catch {
            return .unchanged
        }
    }

    struct Input: Sendable {
        let playID: UUID
        let revision: Revision
        let routeData: Data?
        let rawRouteData: Data?
        let motionData: Data?

        init(_ play: TrackPlayRecord) {
            playID = play.playID
            revision = Revision(play)
            routeData = play.routeData
            rawRouteData = play.rawRouteData
            motionData = play.motionData
        }
    }

    static func prepare(input: Input, in container: ModelContainer, motionHistory: MotionHistory?,
                        transitMatcher: TransitMatcher, roadMatcher: RoadMatcher,
                        rails: (any RailNetworkProvider)?, router: any LegRouter) async -> Self? {
        guard !Task.isCancelled else { return nil }
        let raw = decode(input.rawRouteData)
        guard let source = raw ?? decode(input.routeData) else { return nil }
        let revision = input.revision
        var motion: MotionTimeline?
        if let motionHistory {
            motion = input.motionData.flatMap { try? JSONDecoder().decode(MotionTimeline.self, from: $0) }
            if motion == nil, let start = revision.startedAt, let end = revision.endedAt {
                motion = await motionHistory.timeline(from: start, to: end)
            }
        }
        guard !Task.isCancelled else { return nil }
        let encoder = JSONEncoder()
        let motionData = input.motionData == nil ? motion.flatMap { try? encoder.encode($0) } : nil
        let alreadyMatched = RoadMatchStatus(rawValue: revision.roadMatchRaw ?? "") != nil
        if rails == nil, alreadyMatched {
            return Self(revision: revision, motionData: motionData, correction: nil)
        }
        let transit = transitMatcher.using(motion: motion)
        let nearby = surroundingLocations(start: revision.startedAt, end: revision.endedAt,
                                          window: transit.config.contextWindow, in: container)

        let result: TransitMatchResult
        if let rails, transit.hasCandidates(source, context: nearby) {
            result = await transit.match(source, rails: rails, using: router, context: nearby)
        } else {
            // The stored correction remains current if the track has no potential rail segment.
            if alreadyMatched {
                return Self(revision: revision, motionData: motionData, correction: nil)
            }
            var roads = roadMatcher
            roads.motion = motion
            let road = await roads.match(source, using: router, context: nearby)
            result = TransitMatchResult(route: road.route, matchedLegs: road.matchedLegs,
                                        totalLegs: road.totalLegs, railStretches: 0)
        }
        guard !Task.isCancelled else { return nil }
        let joined = joinNeighbors(of: result.route, playID: input.playID, start: revision.startedAt,
                                   end: revision.endedAt, in: container)
        let update: RouteUpdate?
        if joined != source {
            update = RouteUpdate(joined, data: try? encoder.encode(joined))
        } else if raw != nil, input.routeData != input.rawRouteData {
            // Reverting a previous correction can reuse the saved GPS coordinates.
            update = RouteUpdate(source, data: input.rawRouteData)
        } else {
            update = nil
        }
        let status: RoadMatchStatus = result.totalLegs == 0 ? .skipped
            : result.matchedLegs == result.totalLegs ? .matched
            : result.matchedLegs > 0 ? .partial : .unmatched
        return Self(revision: revision, motionData: motionData, correction: Correction(
            originalData: input.rawRouteData == nil ? input.routeData : nil, route: update, status: status,
            railStretchCount: result.matchedLegs > 0 ? result.railStretches : 0, railsUnavailable: result.railsUnavailable
        ))
    }

    /// Find uncorrected routes and routes whose rail check still needs to run, newest first.
    static func candidateIDs(in container: ModelContainer, checksRails: Bool) throws -> [PersistentIdentifier] {
        try Task.checkCancellation()
        let processed = TrackPlayStatus.processed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && ($0.routeData != nil || $0.rawRouteData != nil)
                && ($0.roadMatchRaw == nil || (checksRails && !$0.railChecked)) },
            sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        descriptor.includePendingChanges = false
        let ids = try ModelContext(container).fetchIdentifiers(descriptor)
        try Task.checkCancellation()
        return ids
    }

    /// Read only the next batch. Later corrections still read neighboring routes after previous saves.
    static func readInputs(_ ids: [PersistentIdentifier], in container: ModelContainer) throws -> [PersistentIdentifier: Input] {
        guard !ids.isEmpty else { return [:] }
        let processed = TrackPlayStatus.processed.rawValue
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
            ids.contains($0.persistentModelID) && $0.statusRaw == processed
        })
        descriptor.propertiesToFetch = [\.playID, \.processedAt, \.roadMatchedAt, \.startedAt, \.endedAt, \.roadMatchRaw,
                                        \.routeData, \.rawRouteData, \.motionData]
        return Dictionary(uniqueKeysWithValues: try context.fetch(descriptor).map { ($0.persistentModelID, Input($0)) })
    }

    static func surroundingLocations(start: Date?, end: Date?, window: TimeInterval,
                                     in container: ModelContainer) -> [TimedCoordinate] {
        guard let start, let end else { return [] }
        let from = start.addingTimeInterval(-window), to = end.addingTimeInterval(window)
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<LocationSample>(predicate: #Predicate {
            $0.timestamp >= from && $0.timestamp <= to && ($0.timestamp < start || $0.timestamp > end)
        }, sortBy: [SortDescriptor(\.timestamp)])
        descriptor.propertiesToFetch = [\.timestamp, \.latitude, \.longitude]
        return (try? context.fetch(descriptor))?.map(\.timedCoordinate) ?? []
    }

    static func joinNeighbors(of route: PlayRoute, playID: UUID, start: Date?, end: Date?,
                              in container: ModelContainer) -> PlayRoute {
        guard let start, let end else { return route }
        let processed = TrackPlayStatus.processed.rawValue
        let from = start.addingTimeInterval(-3 * 3600), to = end.addingTimeInterval(3 * 3600)
        let previousAfter = start.addingTimeInterval(-15), previousBefore = start.addingTimeInterval(1)
        let nextAfter = end.addingTimeInterval(-1), nextBefore = end.addingTimeInterval(15)
        let never = Date.distantPast, farFuture = Date.distantFuture
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
            $0.statusRaw == processed && $0.roadMatchRaw != nil && $0.playID != playID
                && $0.observedAt >= from && $0.observedAt <= to
                && ((($0.endedAt ?? never) >= previousAfter && ($0.endedAt ?? farFuture) <= previousBefore)
                    || (($0.startedAt ?? never) >= nextAfter && ($0.startedAt ?? farFuture) <= nextBefore))
        })
        descriptor.propertiesToFetch = [\.startedAt, \.endedAt, \.routeData]
        let candidates = (try? context.fetch(descriptor)) ?? []
        let previous = candidates.filter { record in
            record.endedAt.map { $0 >= previousAfter && $0 <= previousBefore } ?? false
        }.max { ($0.endedAt ?? never) < ($1.endedAt ?? never) }
        let next = candidates.filter { record in
            record.startedAt.map { $0 >= nextAfter && $0 <= nextBefore } ?? false
        }.min { ($0.startedAt ?? farFuture) < ($1.startedAt ?? farFuture) }
        var route = route
        if let point = previous?.route?.segments.last?.points.last?.coordinate {
            route = route.withStart(at: point, maxShift: 80)
        }
        if let point = next?.route?.segments.first?.points.first?.coordinate {
            route = route.withEnd(at: point, maxShift: 80)
        }
        return route
    }

    private static func decode(_ data: Data?) -> PlayRoute? {
        data.flatMap { try? JSONDecoder().decode(PlayRoute.self, from: $0) }
    }
}
