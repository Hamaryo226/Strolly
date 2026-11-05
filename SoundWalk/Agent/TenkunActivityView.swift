import SwiftUI

/// 点くんが答える前に行った調査（記録・Apple Music など）。
/// 考えている間は1行だけ（きらめく点の輪と、光が流れる文字）で「考え中」→「〇〇を調べています」→「考え中」と入れ替える。
/// 答え始めたら、回答までの時間と調査の詳細を開くボタンを出す。
struct TenkunActivityView: View {
    let message: TenkunMemory.Message
    /// 今答えているところか
    let isActive: Bool

    @State private var showsDetail = false
    @State private var detailDetent: PresentationDetent = .medium

    private var steps: [TenkunMemory.Step] { message.steps ?? [] }
    private var isWorking: Bool { isActive && message.text.isEmpty }

    var body: some View {
        Group {
            if isWorking {
                workingLine
                    .transition(.opacity)
            } else {
                Button {
                    detailDetent = .medium
                    showsDetail = true
                } label: {
                    HStack(spacing: 3) {
                        Text(summary)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("回答の詳細を開く")
                .accessibilityIdentifier("tenkun.activity.details")
                .transition(.opacity)
            }
        }
        .animation(.snappy, value: isWorking)
        .sheet(isPresented: $showsDetail) {
            TenkunActivitySheet(message: message, isActive: isActive, elapsed: elapsed)
                .presentationDetents([.medium, .large], selection: $detailDetent)
                .presentationContentInteraction(.resizes)
                .presentationDragIndicator(.visible)
                .presentationBackground(Color(uiColor: .systemGroupedBackground))
        }
    }

    private var summary: String {
        if let elapsed { return "回答まで \(elapsed)" }
        return steps.isEmpty ? "回答の詳細" : "調べたこと"
    }

    private var elapsed: String? {
        guard let seconds = message.thinkingSeconds, seconds.isFinite else { return nil }
        let s = max(1, Int(seconds.rounded()))
        return s < 60 ? "\(s)秒" : "\(s / 60)分\(s % 60)秒"
    }

    /// 今していること（調べている途中のことがなければ「考え中」）
    private var currentLabel: String {
        steps.last(where: { !$0.isDone })?.title ?? "考え中"
    }

    private var workingLine: some View {
        HStack(spacing: 8) {
            TwinkleDots()
                .frame(width: 16, height: 16)
            ZStack(alignment: .leading) {
                Text(currentLabel)
                    .lineLimit(1)
                    .shimmering()
                    .id(currentLabel)
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }
            .animation(.easeOut(duration: 0.25), value: currentLabel)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(currentLabel)
    }
}

private struct TenkunActivitySheet: View {
    let message: TenkunMemory.Message
    let isActive: Bool
    let elapsed: String?
    @Environment(\.dismiss) private var dismiss

    private var steps: [TenkunMemory.Step] { message.steps ?? [] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    overview
                    if !steps.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("調べたこと")
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(steps) { step in
                                ActivityStepCard(step: step, initiallyExpanded: step.id == steps.first(where: { !$0.sources.isEmpty })?.id)
                            }
                        }
                    }
                }
                .frame(maxWidth: 620)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("回答の詳細")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") { dismiss() }
                        .tint(.primary)
                }
            }
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                ActivityIcon(symbol: isActive ? "ellipsis" : "checkmark", tint: .pink)
                VStack(alignment: .leading, spacing: 3) {
                    Text(isActive ? "回答中" : "回答の概要")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if let elapsed {
                        Text("回答まで \(elapsed)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if let intent = message.intent, !intent.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("読み取った依頼")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(intent)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }
}

private struct ActivityIcon: View {
    let symbol: String
    var tint: Color = .secondary

    var body: some View {
        Image(systemName: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
            .frame(width: 36, height: 36)
            .background(tint.opacity(0.12), in: .rect(cornerRadius: 10))
            .accessibilityHidden(true)
    }
}

private struct ActivityStepCard: View {
    let step: TenkunMemory.Step
    @State private var showsSources: Bool

    init(step: TenkunMemory.Step, initiallyExpanded: Bool) {
        self.step = step
        _showsSources = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                ActivityIcon(symbol: step.kind.symbol)
                Text(step.title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !step.isDone {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("確認中")
                }
            }

            if !step.sources.isEmpty {
                Divider()
                DisclosureGroup(isExpanded: $showsSources) {
                    VStack(spacing: 0) {
                        ForEach(step.sources) { source in
                            ActivitySourceRow(source: source, kind: step.kind)
                            if source.id != step.sources.last?.id { Divider().padding(.leading, 40) }
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("参照した項目・\(step.sources.count)件")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 32)
                }
                .tint(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }
}

private struct ActivitySourceRow: View {
    let source: TenkunMemory.Source
    let kind: TenkunMemory.Step.Kind

    var body: some View {
        if let url = source.url {
            Link(destination: url) { label(opensPage: true) }
                .buttonStyle(.plain)
                .accessibilityHint(kind == .web ? "ウェブページを開く" : "Apple Music で開く")
        } else {
            label(opensPage: false)
        }
    }

    private func label(opensPage: Bool) -> some View {
        HStack(spacing: 10) {
            Group {
                if let url = source.artworkURL {
                    Artwork(url: url, size: 30, cornerRadius: 6)
                } else {
                    Image(systemName: kind.symbol)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 6))
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.name)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if kind == .web, let domain = source.url?.host {
                    Text(domain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if opensPage {
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 5)
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}

/// 調べた先（曲・アーティスト・覚えたこと）。開ける先があれば押すと開く
struct SourceChip: View {
    let source: TenkunMemory.Source
    let kind: TenkunMemory.Step.Kind
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if let url = source.url { openURL(url) }
        } label: {
            HStack(spacing: 6) {
                if source.artworkURL != nil {
                    Artwork(url: source.artworkURL, size: 20, cornerRadius: 10)
                } else {
                    Image(systemName: kind.symbol)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                Text(source.name)
                    .font(.caption)
                    .lineLimit(1)
                    .frame(maxWidth: 200, alignment: .leading)
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .background(Color(uiColor: .tertiarySystemBackground), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityHint(source.url == nil ? "" : kind == .web ? "ウェブページを開く" : "Apple Music で開く")
    }
}

/// 文字の上を光がゆっくり流れる（考え中・調べ中の印）
private struct Shimmer: ViewModifier {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            content
                .overlay {
                    GeometryReader { geo in
                        // 細い光の帯が、文字の上を左から右へ流れる
                        LinearGradient(colors: [.clear, .primary.opacity(0.95), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: 36)
                            .offset(x: phase * (geo.size.width + 36) - 36)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                }
                .onAppear {
                    phase = 0
                    withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { phase = 1 }
                }
        } else {
            content
        }
    }
}

extension View {
    fileprivate func shimmering(active: Bool = true) -> some View {
        modifier(Shimmer(active: active))
    }
}

/// きらめく点の輪（考え中・調べ中の印）。外の輪・内の輪・真ん中の点が、それぞれの間合いで明るく・大きくなる
private struct TwinkleDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 点の位置（輪の大きさに対する割合）と、きらめく間合い
    private static let dots: [(x: CGFloat, y: CGFloat, phase: Double)] = {
        var dots: [(CGFloat, CGFloat, Double)] = []
        for (ring, count) in [(1.0, 10), (0.55, 6)] {
            for i in 0..<count {
                let angle = Double(i) / Double(count) * 2 * .pi + ring * 0.6
                dots.append((CGFloat(cos(angle) * ring), CGFloat(sin(angle) * ring), Double((i * 7 + count * 3) % 11) / 11 * 2 * .pi))
            }
        }
        dots.append((0, 0, 1.3))
        return dots
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Canvas { gc, size in
                let radius = min(size.width, size.height) / 2 - 1.5
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                for dot in Self.dots {
                    let wave = reduceMotion ? 0.5 : 0.5 + 0.5 * sin(t * 4 + dot.phase)
                    let r = 0.7 + 0.8 * wave
                    let p = CGPoint(x: center.x + dot.x * radius, y: center.y + dot.y * radius)
                    gc.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                            with: .color(.secondary.opacity(0.35 + 0.65 * wave)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
