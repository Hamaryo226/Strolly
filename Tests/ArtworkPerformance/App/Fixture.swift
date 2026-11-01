import SwiftUI

@main struct PerformanceFixture: App {
    var body: some Scene { WindowGroup { FixtureRoot() } }
}
private struct FixtureRoot: View {
    @State private var shown = false
    @State private var presentation = PlayerPresentation()
    @Namespace private var zoom
    var body: some View {
        Button("Open player") { presentation = PlayerPresentation(); shown = true }
            .padding().background(.blue).matchedTransitionSource(id: "player", in: zoom)
            .fullScreenCover(isPresented: $shown) {
                VStack {
                    Text("Artwork").font(.largeTitle)
                    Text("Controls ready")
                        .modifier(PlayerChromeVisibility(visible: presentation.isVisible))
                        .accessibilityIdentifier("controls")
                    Button("Close") { shown = false }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
                .foregroundStyle(.white)
                .background { PlayerPresentationReader(presentation: presentation) }
                .navigationTransition(.zoom(sourceID: "player", in: zoom))
            }
    }
}
