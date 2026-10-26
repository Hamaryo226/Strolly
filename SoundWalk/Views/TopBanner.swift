import SwiftUI
import UIKit

/// 画面の上からスッと出る知らせ（操作の失敗・「ライブラリに追加しました」など）。
/// どの画面・シートの上にも出せるよう、アプリの画面とは別の透明なウインドウに描く
/// （シートはアプリのウインドウとは別の層に出るので、アプリのウインドウの中に描くとシートの下に隠れる）。
/// 画面の中の並びを押し下げたり、ほかの描画に重なって触れなくしたりしない（知らせの外のタッチは下の画面に通す）。
/// しばらくしたら自分で上に戻る。上にはらうか、タップで早く消せる
@MainActor
@Observable
final class TopBanner {
    static let shared = TopBanner()

    enum Kind: Equatable {
        case error
        case done

        var symbol: String {
            switch self {
            case .error: "exclamationmark.triangle.fill"
            case .done: "checkmark.circle.fill"
            }
        }

        var tint: Color {
            switch self {
            case .error: .red
            case .done: .green
            }
        }

        /// 失敗は読む時間を長めに
        var duration: Duration {
            switch self {
            case .error: .seconds(5)
            case .done: .seconds(2)
            }
        }
    }

    struct Item: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let kind: Kind
    }

    private(set) var current: Item?
    /// 出ている知らせの枠（ウインドウの座標）。この中のタッチだけを受ける
    @ObservationIgnored fileprivate var frame: CGRect = .null
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var window: PassthroughWindow?

    private init() {}

    /// 操作の失敗を知らせる
    func error(_ text: String) { show(text, kind: .error) }

    /// 操作の失敗を、何をすればよいか分かる文で知らせる。取り消されただけ（続けて押した・あとから別の曲を頼んだ）なら知らせない
    func report(_ error: Error) {
        guard !AppleMusicError.isCancellation(error) else { return }
        self.error(AppleMusicError.message(for: error) ?? error.localizedDescription)
    }

    /// 操作が済んだことを知らせる
    func done(_ text: String) { show(text, kind: .done) }

    func show(_ text: String, kind: Kind) {
        // 同じ知らせが続いたときは出し直さず、消えるまでの時間だけ延ばす
        if current?.text != text || current?.kind != kind {
            withAnimation(.spring(duration: 0.45, bounce: 0.2)) { current = Item(text: text, kind: kind) }
        }
        if kind == .error { UINotificationFeedbackGenerator().notificationOccurred(.error) }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: kind.duration)
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    func dismiss() {
        hideTask?.cancel()
        hideTask = nil
        withAnimation(.snappy(duration: 0.3)) { current = nil }
    }

    /// アプリの画面のウインドウシーンに、知らせのウインドウを重ねる（1回だけ）
    fileprivate func install(in scene: UIWindowScene) {
        guard window == nil else { return }
        let window = PassthroughWindow(windowScene: scene)
        let host = UIHostingController(rootView: TopBannerView(banner: self))
        host.view.backgroundColor = .clear
        window.rootViewController = host
        // シート・メニューより上
        window.windowLevel = .alert + 1
        window.isHidden = false
        self.window = window
    }
}

/// 知らせのウインドウ。知らせの上のタッチだけを受け、ほかは下のアプリの画面に通す
/// （SwiftUI の中身は1つの UIView に描かれるので、どの部分に触れたかは知らせの枠で決める）
private final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let inside = MainActor.assumeIsolated { TopBanner.shared.current != nil && TopBanner.shared.frame.contains(point) }
        return inside ? super.hitTest(point, with: event) : nil
    }
}

private struct TopBannerView: View {
    let banner: TopBanner
    @State private var drag: CGFloat = 0

    var body: some View {
        VStack {
            if let item = banner.current {
                HStack(spacing: 10) {
                    Image(systemName: item.kind.symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(item.kind.tint)
                    Text(item.text)
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassCard(cornerRadius: 24)
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .padding(.horizontal, 16)
                .offset(y: min(drag, 0))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { banner.frame = $0 }
                .id(item.id)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onTapGesture { banner.dismiss() }
                .gesture(DragGesture()
                    .onChanged { drag = $0.translation.height }
                    .onEnded { value in
                        if value.translation.height < -20 { banner.dismiss() }
                        withAnimation(.snappy) { drag = 0 }
                    })
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isStaticText)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: banner.current) { _, item in
            // 読み上げを使っている人にも伝える
            if let item { AccessibilityNotification.Announcement(item.text).post() }
        }
    }
}

extension View {
    /// アプリの画面に、上から出る知らせのウインドウを重ねる（いちばん外の画面に1回だけ付ける）
    func topBannerHost() -> some View {
        background(TopBannerInstaller().frame(width: 0, height: 0))
    }
}

/// 画面に置かれたら、そのウインドウシーンに知らせのウインドウを重ねる
private struct TopBannerInstaller: UIViewRepresentable {
    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene else { return }
            MainActor.assumeIsolated { TopBanner.shared.install(in: scene) }
        }
    }

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ uiView: Probe, context: Context) {}
}
