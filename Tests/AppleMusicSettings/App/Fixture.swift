import MusicKit
import SwiftUI

@main struct AuthFixture: App {
    init() { AppleMusicWebSettings.migrateIfNeeded() }
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                List {
                    NavigationLink("Apple Music") {
                        List {
                            NavigationLink("歌詞・動画と認証") { AppleMusicConnectionSettingsView() }
                        }.navigationTitle("Apple Music")
                    }
                }.navigationTitle("設定")
            }
        }
    }
}

// Only unrelated catalog/cache dependencies are substituted. The production UI,
// public authentication bootstrap and Keychain client are compiled unchanged.
// A distinct signed bundle isolates this fixture's Keychain from the user's app.
@MainActor final class AppleMusicCatalog {
    static let shared = AppleMusicCatalog()
    static let isAuthorized = false
    func song(id: String) async throws -> Song { throw CancellationError() }
}
actor LyricsService {
    static let shared = LyricsService()
    func clearCache() {}
}
