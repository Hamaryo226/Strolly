import XCTest

final class MigrationTests: XCTestCase {
    func testMigrationPreservesChoicesAndRemovesOldCacheOnlyOnce() throws {
        let name = "SettingsMigration-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: cache) }
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("old lyrics".utf8).write(to: cache.appendingPathComponent("old.json"))
        defaults.set(false, forKey: "researchAppleLyrics")
        defaults.set(true, forKey: "researchAppleMotionArtwork")
        defaults.set(7, forKey: "researchAppleMusicRevision")
        defaults.set("us", forKey: "researchAppleStorefront")
        defaults.set(true, forKey: "lyricsLRCLIBEnabled")
        defaults.set(true, forKey: "lyricsPetitLyricsEnabled")
        AppleMusicWebSettings.migrateIfNeeded(defaults: defaults, cacheDirectory: cache)
        XCTAssertEqual(defaults.object(forKey: AppleMusicWebSettings.lyricsKey) as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: AppleMusicWebSettings.motionKey) as? Bool, true)
        XCTAssertEqual(defaults.integer(forKey: AppleMusicWebSettings.revisionKey), 7)
        XCTAssertEqual(defaults.string(forKey: AppleMusicWebSettings.storefrontKey), "us")
        for key in ["researchAppleLyrics", "researchAppleMotionArtwork", "researchAppleMusicRevision", "researchAppleStorefront", "lyricsLRCLIBEnabled", "lyricsPetitLyricsEnabled"] {
            XCTAssertNil(defaults.object(forKey: key))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        defaults.set(true, forKey: AppleMusicWebSettings.lyricsKey)
        AppleMusicWebSettings.migrateIfNeeded(defaults: defaults, cacheDirectory: cache)
        XCTAssertTrue(defaults.bool(forKey: AppleMusicWebSettings.lyricsKey))
    }

    func testExistingProductionSettingsAreNotOverwritten() {
        let name = "SettingsMigration-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "researchAppleLyrics")
        defaults.set(true, forKey: AppleMusicWebSettings.lyricsKey)
        AppleMusicWebSettings.migrateIfNeeded(defaults: defaults, cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(name))
        XCTAssertTrue(defaults.bool(forKey: AppleMusicWebSettings.lyricsKey))
    }
}
