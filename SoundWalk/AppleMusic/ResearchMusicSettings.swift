import Foundation

enum ResearchMusicSettings {
    static let lyricsKey = "researchAppleLyrics"
    static let motionKey = "researchAppleMotionArtwork"
    static let revisionKey = "researchAppleMusicRevision"

    static var lyricsEnabled: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: lyricsKey)
        #else
        false
        #endif
    }

    static var motionEnabled: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: motionKey)
        #else
        false
        #endif
    }

    static var revision: Int { UserDefaults.standard.integer(forKey: revisionKey) }
}
