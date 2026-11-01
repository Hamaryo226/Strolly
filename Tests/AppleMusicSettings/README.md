# Apple Music settings regression fixture

Builds the production settings view, web authentication client and settings
migration in Release. Only unrelated catalog and lyric-cache dependencies are
substituted; these tests do not request real Apple Music content.

The fixture has a separate signed bundle ID, so its Keychain is isolated from the
SoundWalk app. UI tests save and delete a dummy token, check that saved secrets
are never put back into input fields, and navigate through the Apple Music item.
Unit tests use isolated UserDefaults suites and temporary directories to verify
migration of preferences and removal of the old cache.

```sh
mkdir -p /tmp/AppleMusicSettingsRegression
xcodegen generate --spec Tests/AppleMusicSettings/project.yml --project /tmp/AppleMusicSettingsRegression
xcodebuild -project /tmp/AppleMusicSettingsRegression/AppleMusicSettingsRegression.xcodeproj \
  -scheme AppleMusicSettingsRegression -configuration Release \
  -destination 'platform=iOS Simulator,id=<UDID>' \
  -derivedDataPath /tmp/AppleMusicSettingsRegression/build test
```

Keep signing enabled for simulator Keychain tests. Screenshots are attached to
the test result. Live lyric/video access still needs account-specific device
verification with the user's own credentials entered in the app.
