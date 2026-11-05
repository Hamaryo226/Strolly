import SwiftUI

/// 点くんの返事の文。「## 見出し」と「- 箇条書き」を見やすく出す（太字は文の中で）
struct TenkunRichText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let line):
                    Text(Self.inline(line))
                        .font(.title3.weight(.bold))
                        .padding(.top, 8)
                case .bullet(let line):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.secondary)
                        Text(Self.inline(line))
                    }
                case .paragraph(let line):
                    Text(Self.inline(line))
                }
            }
        }
        .lineSpacing(3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private enum Block {
        case heading(String), bullet(String), paragraph(String)
    }

    private var blocks: [Block] {
        text.components(separatedBy: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            if line.hasPrefix("#") {
                return .heading(line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces))
            }
            for mark in ["- ", "* ", "・", "• "] where line.hasPrefix(mark) {
                return .bullet(String(line.dropFirst(mark.count)))
            }
            return .paragraph(line)
        }
    }

    private static func inline(_ line: String) -> AttributedString {
        var result = (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(line)
        // 出典リンクは、実際に取得した URL をアプリ側で表示する。
        result.link = nil
        return result
    }
}

/// Apple Music のアーティストのカード
struct TenkunArtistCard: View {
    let profile: TenkunMemory.ArtistProfile
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if !profile.facts.isEmpty {
                section("基本情報") {
                    ForEach(profile.facts) { fact in row(fact.label, fact.value) }
                }
            }
            if !profile.members.isEmpty {
                section("メンバー") {
                    ForEach(profile.members) { member in row(member.label, member.value) }
                }
            }
            if !profile.topSongs.isEmpty || profile.latest != nil {
                section("代表曲・作品") {
                    if !profile.topSongs.isEmpty {
                        Text(profile.topSongs.map { "「\($0)」" }.joined(separator: " "))
                            .font(.subheadline)
                    }
                    if let latest = profile.latest { row("最新作", latest) }
                }
            }

        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 18))
    }

    private var header: some View {
        Button {
            if let url = profile.url { openURL(url) }
        } label: {
            HStack(spacing: 12) {
                Artwork(url: profile.artworkURL, size: 56, cornerRadius: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.name)
                        .font(.title3.weight(.bold))
                    if !profile.genres.isEmpty {
                        Text(profile.genres.joined(separator: "・"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if profile.url != nil {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(profile.url == nil ? "" : "Apple Music で開く")
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .frame(minWidth: 72, alignment: .leading)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
