import SwiftData
import SwiftUI

@main
struct SoundWalkApp: App {
    private let container: ModelContainer
    @State private var model: AppModel

    init() {
        do {
            let container = try ModelContainer(for: Schema(PersistenceSchema.models))
            self.container = container
            _model = State(initialValue: AppModel(container: container))
        } catch {
            fatalError("ModelContainer の作成に失敗: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
        .modelContainer(container)
    }
}
