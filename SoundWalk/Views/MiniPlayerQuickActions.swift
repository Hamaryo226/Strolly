import SwiftUI
import UIKit

@MainActor @Observable
final class MiniPlayerQuickActionsSession {
    enum Contact: Equatable {
        case held(CGPoint)
        case released(CGPoint)
    }

    let trackID: String
    let source: CGRect
    /// nil のときはアクセシビリティ操作で開いたメニュー。
    var contact: Contact?

    init(trackID: String, source: CGRect, contact: Contact?) {
        self.trackID = trackID
        self.source = source
        self.contact = contact
    }
}

/// ジャケットの外まで、押し始めた指をそのまま追跡する。
struct MiniPlayerQuickActionsPress: UIViewRepresentable {
    let onTap: () -> Void
    let onPress: (UIGestureRecognizer.State, CGPoint) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isExclusiveTouch = true
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true

        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pressed(_:)))
        press.minimumPressDuration = 0.42
        press.allowableMovement = 14
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        // 長押しが終わった指でタップを発生させない。
        tap.require(toFail: press)
        view.addGestureRecognizer(press)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.onPress = onPress
        context.coordinator.onTap = onTap
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject {
        var onPress: ((UIGestureRecognizer.State, CGPoint) -> Void)?
        var onTap: (() -> Void)?

        @objc func pressed(_ recognizer: UILongPressGestureRecognizer) {
            onPress?(recognizer.state, recognizer.location(in: recognizer.view?.window))
        }

        @objc func tapped() { onTap?() }
    }
}

enum MiniPlayerQuickAction: String, CaseIterable {
    case previous, favorite, next

    var title: String {
        switch self {
        case .previous: "前の曲"
        case .favorite: "お気に入りに追加"
        case .next: "次の曲"
        }
    }

    var symbol: String {
        switch self {
        case .previous: "backward.end.fill"
        case .favorite: "star.fill"
        case .next: "forward.end.fill"
        }
    }

    /// ジャケットから画面の内側へ扇状に広がる。
    var distance: CGSize {
        switch self {
        case .previous: CGSize(width: 137, height: 41)
        case .favorite: CGSize(width: 94, height: 106)
        case .next: CGSize(width: 22, height: 145)
        }
    }
}

@available(iOS 26.0, *)
struct MiniPlayerQuickActions: View {
    let source: CGRect
    let viewport: CGRect
    let session: MiniPlayerQuickActionsSession
    let onAction: (MiniPlayerQuickAction) -> Void
    let onDismiss: () -> Void

    @Environment(\.reducesMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var revealed = false
    @State private var highlighted: MiniPlayerQuickAction?
    @Namespace private var glass

    private let buttonSize: CGFloat = 54
    private let highlightedScale: CGFloat = 1.18
    private var origin: CGPoint { CGPoint(x: source.midX, y: source.midY) }

    var body: some View {
        ZStack {
            Color.black.opacity(revealed ? 0.42 : 0)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
                .accessibilityHidden(true)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: revealed)

            GlassEffectContainer(spacing: 10) {
                ZStack {
                    ForEach(Array(MiniPlayerQuickAction.allCases.enumerated()), id: \.element) { index, action in
                        let glassStyle: Glass = action == .favorite ? .regular.tint(AppTabs.tint.opacity(0.66)) : .regular
                        let isHighlighted = highlighted == action
                        let scale = (revealed ? 1 : 0.24) * (isHighlighted ? highlightedScale : 1)
                        circleButton(action, glassStyle: glassStyle, scale: scale)
                            .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.36), value: isHighlighted)
                            .opacity(revealed ? 1 : 0)
                            .position(revealed ? position(for: action) : origin)
                            .animation(reduceMotion ? nil : .spring(duration: 0.38, bounce: 0.33)
                                .delay(Double(index) * 0.035), value: revealed)
                    }
                }
            }
            .environment(\.colorScheme, .dark)
            .allowsHitTesting(session.contact == nil)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("tabs.miniPlayer.quickActions")
        .accessibilityAction(.escape, onDismiss)
        .accessibilityAction(named: Text("閉じる"), onDismiss)
        .onAppear { revealed = true }
        .onChange(of: session.contact, initial: true) { _, contact in
            switch contact {
            case .held(let point): highlighted = action(at: point)
            case .released(let point):
                if let action = action(at: point) { onAction(action) }
                else { onDismiss() }
            case nil: break
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: revealed) { _, isRevealed in isRevealed }
        .sensoryFeedback(.selection, trigger: highlighted) { _, action in action != nil }
    }

    private func circleButton(_ action: MiniPlayerQuickAction, glassStyle: Glass, scale: CGFloat) -> some View {
        let diameter = buttonSize * scale
        return Button { onAction(action) } label: {
            Image(systemName: action.symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .scaleEffect(scale, anchor: .center)
                .frame(width: diameter, height: diameter, alignment: .center)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        // ガラスには拡大後の枠を渡し、ドラッグ中の拡大はボタンとアイコンで揃える。
        .glassEffect(glassStyle.interactive(session.contact == nil), in: .circle)
        .glassEffectID(action.rawValue, in: glass)
        .accessibilityLabel(action.title)
        .accessibilityIdentifier("tabs.miniPlayer.quick.\(action.rawValue)")
    }

    private func position(for action: MiniPlayerQuickAction) -> CGPoint {
        let inward: CGFloat = layoutDirection == .rightToLeft ? 1 : -1
        let margin = buttonSize / 2 + 8
        return CGPoint(x: min(viewport.width - margin, max(margin, origin.x + inward * action.distance.width)),
                       y: max(margin, origin.y - action.distance.height))
    }

    private func action(at point: CGPoint) -> MiniPlayerQuickAction? {
        let local = CGPoint(x: point.x - viewport.minX, y: point.y - viewport.minY)
        return MiniPlayerQuickAction.allCases.first { action in
            let center = position(for: action)
            let scale = highlighted == action ? highlightedScale : 1
            return hypot(local.x - center.x, local.y - center.y) <= buttonSize * scale / 2
        }
    }
}
