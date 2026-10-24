import MapKit
import SoundWalkCore
import SwiftUI

/// 地図を長押しした辺りで聴いた曲（全部の日から）。よく聴いた順に並べ、1曲ずつ・まとめて再生できる
struct NearbySongs: Identifiable {
    struct Song: Identifiable {
        var id: String { trackID }
        let trackID: String
        let title: String
        let artist: String
        let artworkURL: URL?
        let count: Int
        let lastHeard: Date
    }

    let id = UUID()
    let radiusMeters: Double
    let songs: [Song]

    /// plays のうち、ルートが point から radius 以内を通る曲をまとめる
    static func find(near point: GeoPoint, radius: Double, plays: [TrackPlayRecord],
                     lines: (TrackPlayRecord) -> [[CLLocationCoordinate2D]]) -> NearbySongs {
        let center = MKMapPoint(point.clCoordinate)
        // MKMapPoint の1単位が何メートルか（その緯度で）
        let pointsPerMeter = MKMapPointsPerMeterAtLatitude(point.latitude)
        let limit = radius * pointsPerMeter
        let box = MKMapRect(x: center.x - limit, y: center.y - limit, width: limit * 2, height: limit * 2)
        var groups: [String: [TrackPlayRecord]] = [:]
        for play in plays {
            let passes = lines(play).contains { line in
                zip(line, line.dropFirst()).contains { a, b in
                    let pa = MKMapPoint(a), pb = MKMapPoint(b)
                    // 先に、線の端を囲む四角が範囲にかかるかで外す（ほとんどの曲はここで外れる）
                    let segmentBox = MKMapRect(x: min(pa.x, pb.x), y: min(pa.y, pb.y),
                                               width: abs(pa.x - pb.x) + 1, height: abs(pa.y - pb.y) + 1)
                    guard segmentBox.intersects(box) else { return false }
                    return distance(from: center, toSegment: pa, pb) <= limit
                } || (line.count == 1 && MKMapPoint(line[0]).distance(to: center) <= radius)
            }
            if passes { groups[play.trackID, default: []].append(play) }
        }
        let songs = groups.values.compactMap { plays -> Song? in
            guard let latest = plays.max(by: { $0.observedAt < $1.observedAt }) else { return nil }
            return Song(trackID: latest.trackID, title: latest.title, artist: latest.artist, artworkURL: latest.artworkURL,
                        count: plays.count, lastHeard: latest.startedAt ?? latest.observedAt)
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.lastHeard > $1.lastHeard }
        return NearbySongs(radiusMeters: radius, songs: songs)
    }

    /// 点から線分までの距離（MKMapPoint の平面で）
    private static func distance(from p: MKMapPoint, toSegment a: MKMapPoint, _ b: MKMapPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

extension View {
    /// 長押しした辺りで聴いた曲のシート（地図の詳細シートとは別の画面に付ける。同じ画面に2つ付けると片方しか出ない）
    func nearbySongsSheet(_ nearby: Binding<NearbySongs?>) -> some View {
        background {
            Color.clear.sheet(item: nearby) { NearbySongsSheet(nearby: $0) }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: nearby.wrappedValue?.id)
    }
}

struct NearbySongsSheet: View {
    let nearby: NearbySongs
    @Environment(\.dismiss) private var dismiss
    @State private var errorText: String?

    private var playable: [NearbySongs.Song] { nearby.songs.filter { MusicLinks.isCatalogID($0.trackID) } }

    var body: some View {
        NavigationStack {
            List {
                if nearby.songs.isEmpty {
                    ContentUnavailableView("この辺りで聴いた曲はありません", systemImage: "music.note",
                                           description: Text("地図を近づけるか、ルートの上を長押ししてください"))
                } else {
                    Section {
                        Button {
                            play(playable.map(\.trackID))
                        } label: {
                            Label("まとめて再生（よく聴いた順）", systemImage: "play.fill")
                        }
                        .disabled(playable.isEmpty)
                    } footer: {
                        if let errorText { Text(errorText).foregroundStyle(.red) }
                    }
                    Section {
                        ForEach(nearby.songs) { song in
                            Button { play([song.trackID]) } label: { row(song) }
                                .buttonStyle(.plain)
                                .disabled(!MusicLinks.isCatalogID(song.trackID))
                        }
                    } header: {
                        Text("\(nearby.songs.count)曲（半径 \(Int(nearby.radiusMeters))m）")
                    }
                }
            }
            .navigationTitle("この辺りで聴いた曲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ song: NearbySongs.Song) -> some View {
        HStack(spacing: 12) {
            Artwork(url: song.artworkURL, size: 44, cornerRadius: 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(song.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(song.count)回").font(.caption.weight(.semibold))
                Text(song.lastHeard.formatted(.dateTime.month().day())).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    private func play(_ trackIDs: [String]) {
        guard !trackIDs.isEmpty else { return }
        errorText = nil
        Task {
            do {
                try await AppleMusicCatalog.shared.play(trackIDs: trackIDs, from: 0)
                dismiss()
            } catch {
                errorText = PlayerSheet.message(for: error)
            }
        }
    }
}
