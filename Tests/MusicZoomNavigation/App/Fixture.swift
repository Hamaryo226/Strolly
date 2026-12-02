import SwiftUI

// The fixture substitutes only catalog content; navigation and gesture code are production code.
enum MusicRoute: Hashable { case album(Int) }

@main struct MusicZoomRegressionApp: App {
    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("--launch-zoom-fixture") {
                LaunchFixture()
            } else { NavigationStack { FixturePage(title: "Home") } }
        }
    }
}

struct MusicPage: View {
    let route: MusicRoute
    let onOpenPlayer: () -> Void
    var body: some View { FixturePage(title: "Album") }
}

struct FixturePage: View {
    let title: String
    @State private var next: MusicDestination?
    @State private var scrolledDuringZoom = false
    @State private var dragging = false
    private var horizontal: Bool { ProcessInfo.processInfo.arguments.contains("--horizontal-source") && title == "Home" }

    var body: some View {
        ScrollView(horizontal ? .horizontal : .vertical) {
            if horizontal {
                LazyHStack { items }.padding()
            } else {
                LazyVStack { items }.padding()
            }
        }
        .onScrollPhaseChange { _, phase in dragging = phase == .interacting }
        .onScrollGeometryChange(for: CGFloat.self) { horizontal ? $0.contentOffset.x : $0.contentOffset.y } action: { old, new in
            let animating = launchZoomOverlayIsVisible()
            // Layout changes when a page reappears must not count as user scrolling.
            if dragging && abs(new - old) > 1 && animating { scrolledDuringZoom = true }
        }
        .safeAreaInset(edge: .bottom) {
            Text(scrolledDuringZoom ? "Scrolled during zoom" : "No scroll during zoom")
                .accessibilityIdentifier("scroll-proof")
        }
        .navigationTitle(title)
        .toolbar { Button("Plain") { next = MusicDestination(route: .album(99)) } }
        .musicDestination($next, onOpenPlayer: {})
    }

    private var items: some View {
        ForEach(0..<30) { i in
            MusicZoomButton(key: "item-\(i)", wholeLabel: true) {
                next = MusicDestination(route: .album(i), artworkSourceID: $0)
            } label: {
                RoundedRectangle(cornerRadius: 14).fill(.blue.gradient)
                    .frame(width: horizontal ? 160 : nil, height: 150)
                    .overlay { Text("Item \(i)").foregroundStyle(.white) }
            }.accessibilityIdentifier("item-\(i)")
        }
    }
}

@MainActor private func launchZoomOverlayIsVisible() -> Bool {
    func contains(_ view: UIView) -> Bool {
        if view.accessibilityIdentifier == "launch-zoom-overlay" { return true }
        return view.subviews.contains(where: contains)
    }
    return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .flatMap(\.windows).contains(where: contains)
}

private struct LaunchFixture: View {
    @State private var selection = 0
    @State private var source = CGRect.zero
    private var tabbed: Bool { ProcessInfo.processInfo.arguments.contains("--launch-tabbed") }
    var body: some View {
        if tabbed {
            TabView(selection: $selection) {
                NavigationStack { home }.tabItem { Label("Home", systemImage: "house") }.tag(0)
                NavigationStack { FixturePage(title: "Music") }.tabItem { Label("Music", systemImage: "music.note") }.tag(1)
            }
        } else if selection == 0 {
            NavigationStack { home }
        } else {
            NavigationStack { FixturePage(title: "Music") }
        }
    }
    private var home: some View {
        Button {
            LaunchZoom.run(from: source) {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { selection = 1 }
            } completion: {}
        } label: {
            Text("Apple Music").font(.title).frame(width: 180, height: 180).background(.pink, in: RoundedRectangle(cornerRadius: 22))
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { source = $0 }
        .navigationTitle("Home")
    }
}
