import Foundation

/// Debug / Release 共通の Apple Music の取得設定。
enum AppleMusicWebSettings {
    static let lyricsKey = "appleMusicLyrics"
    static let motionKey = "appleMusicMotionArtwork"
    static let revisionKey = "appleMusicSettingsRevision"
    static let storefrontKey = "appleMusicStorefront"

    static var lyricsEnabled: Bool { UserDefaults.standard.object(forKey: lyricsKey) as? Bool ?? true }
    static var motionEnabled: Bool { UserDefaults.standard.object(forKey: motionKey) as? Bool ?? true }
    static var revision: Int { UserDefaults.standard.integer(forKey: revisionKey) }
    static var storefront: String { UserDefaults.standard.string(forKey: storefrontKey) ?? "jp" }

    /// 保存済みの認証情報は同じ Keychain 項目を使い、再入力なしで引き継ぐ。
    static func migrateIfNeeded(defaults: UserDefaults = .standard, cacheDirectory: URL? = nil) {
        let marker = "appleMusicProductionMigrationV1"
        guard !defaults.bool(forKey: marker) else { return }
        for (old, new) in [("researchAppleLyrics", lyricsKey), ("researchAppleMotionArtwork", motionKey),
                           ("researchAppleMusicRevision", revisionKey), ("researchAppleStorefront", storefrontKey)] {
            if defaults.object(forKey: new) == nil, let value = defaults.object(forKey: old) { defaults.set(value, forKey: new) }
            defaults.removeObject(forKey: old)
        }
        for key in ["lyricsLRCLIBEnabled", "lyricsPetitLyricsEnabled"] { defaults.removeObject(forKey: key) }
        // 取得元を区別できない旧キャッシュは再利用しない。
        let directory = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lyrics", isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
            defaults.set(true, forKey: marker)
        } catch {
            // 削除できなかった場合は次回起動時に再試行する。旧キャッシュを読む処理はない。
        }
    }
}
