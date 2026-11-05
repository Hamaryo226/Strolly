import SoundWalkCore
import SwiftUI

/// 点くんが提案したプレイリスト。ヘッダーから全曲一覧を開く。
struct TenkunPlaylistCard: View {
    let messageID: UUID
    let proposal: TenkunMemory.PlaylistProposal
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var isSaving = false
    @State private var showsPlaylist = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            actions
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .fill(Color(uiColor: .secondarySystemBackground))
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.pink.opacity(0.09), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 82)
                        .clipShape(.rect(topLeadingRadius: 18, topTrailingRadius: 18))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(.primary.opacity(0.08))
                .allowsHitTesting(false)
        }
        .sheet(isPresented: $showsPlaylist) {
            TenkunPlaylistSheet(title: proposal.title, reason: proposal.reason, tracks: proposal.tracks, play: play(from:))
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    private var header: some View {
        Button {
            showsPlaylist = true
        } label: {
            HStack(spacing: 9) {
                cover
                VStack(alignment: .leading, spacing: 2) {
                    Text(proposal.title)
                        .font(.headline)
                        .lineLimit(2)
                    Text(proposal.tracks.isEmpty ? "0曲" : "全\(proposal.tracks.count)曲を見る")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.pink)
                    if !proposal.reason.isEmpty {
                        Text(proposal.reason)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !proposal.tracks.isEmpty {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(proposal.tracks.isEmpty)
        .accessibilityLabel(proposal.title)
        .accessibilityValue("\(proposal.tracks.count)曲")
        .accessibilityHint("全曲一覧を開く")
        .accessibilityIdentifier("tenkun.playlist.open")
    }

    private var cover: some View {
        let urls = proposal.tracks.prefix(12).compactMap(\.artworkURL)
        let distinct = urls.reduce(into: [URL]()) { result, url in
            if !result.contains(url) { result.append(url) }
        }
        return Group {
            if distinct.count >= 4 {
                Grid(horizontalSpacing: 1, verticalSpacing: 1) {
                    GridRow {
                        Artwork(url: distinct[0], size: 24, cornerRadius: 0)
                        Artwork(url: distinct[1], size: 24, cornerRadius: 0)
                    }
                    GridRow {
                        Artwork(url: distinct[2], size: 24, cornerRadius: 0)
                        Artwork(url: distinct[3], size: 24, cornerRadius: 0)
                    }
                }
            } else if let url = distinct.first {
                Artwork(url: url, size: 49, cornerRadius: 0)
            } else {
                Image(systemName: "music.note.list")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.pink)
                    .frame(width: 49, height: 49)
                    .background(.pink.opacity(0.12))
            }
        }
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                playButton
                saveButton
            }
            VStack(spacing: 8) {
                playButton
                saveButton
            }
        }
        .controlSize(.small)
    }

    private var playButton: some View {
        Button {
            play(from: 0)
        } label: {
            Label("再生", systemImage: "play.fill")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .glassProminentButton()
        .tint(.pink)
        .disabled(proposal.tracks.isEmpty)
        .accessibilityIdentifier("tenkun.playlist.play")
    }

    private var saveButton: some View {
        Button {
            if let url = proposal.savedURL { openURL(url) } else { save() }
        } label: {
            Group {
                if isSaving {
                    ProgressView()
                } else if proposal.isSaved {
                    Label(proposal.savedURL == nil ? "保存済み" : "開く",
                          systemImage: proposal.savedURL == nil ? "checkmark" : "arrow.up.right")
                } else {
                    Label("保存", systemImage: "plus")
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 62, minHeight: 36)
        }
        .glassButton()
        .disabled(isSaving || (proposal.isSaved ? proposal.savedURL == nil : proposal.tracks.isEmpty))
        .accessibilityLabel(isSaving ? "保存中" : proposal.savedURL != nil ? "Apple Music で開く" : proposal.isSaved ? "保存済み" : "Apple Music に保存")
        .accessibilityIdentifier("tenkun.playlist.save")
    }

    private func play(from index: Int) {
        Task {
            do {
                try await model.play(tracks: proposal.tracks, from: index)
            } catch {
                TopBanner.shared.report(error)
            }
        }
    }

    private func save() {
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                let url = try await AppleMusicCatalog.shared.createPlaylist(
                    name: proposal.title, description: proposal.reason.isEmpty ? nil : proposal.reason,
                    songIDs: proposal.tracks.map(\.id))
                var saved = proposal
                saved.isSaved = true
                saved.savedURL = url
                TenkunMemory.shared.update(messageID, playlist: saved)
                TenkunMemory.shared.save()
            } catch {
                TopBanner.shared.report(error)
            }
        }
    }
}

private struct TenkunPlaylistSheet: View {
    let title: String
    let reason: String
    let tracks: [TrackInfo]
    let play: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                        TenkunTrackButton(track: track) { play(index) }
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(tracks.count)曲")
                        if !reason.isEmpty { Text(reason) }
                    }
                    .textCase(nil)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }
}

struct TenkunTrackButton: View {
    let track: TrackInfo
    var standalone = false
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            HStack(spacing: 10) {
                Artwork(url: track.artworkURL, size: 36, cornerRadius: 6)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "play.fill")
                    .font((standalone ? Font.subheadline : .caption2).weight(.semibold))
                    .foregroundStyle(standalone ? AnyShapeStyle(Color.pink) : AnyShapeStyle(.tertiary))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .padding(.horizontal, standalone ? 12 : 0)
            .padding(.vertical, standalone ? 5 : 0)
            .background {
                if standalone {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color(uiColor: .secondarySystemBackground))
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(standalone ? "この曲を再生" : "この曲から再生")
    }
}
