# Music zoom navigation regression tests

This standalone fixture compiles `SoundWalk/Views/MusicZoom.swift` directly.
Only album/catalog content is replaced.
No Apple Music account or network connection is needed.

From the repository root, choose an available simulator UDID, then run:

```sh
mkdir -p /tmp/MusicZoomRegression
xcodegen generate --spec Tests/MusicZoomNavigation/project.yml --project /tmp/MusicZoomRegression
xcodebuild -project /tmp/MusicZoomRegression/MusicZoomRegression.xcodeproj \
  -scheme MusicZoomRegression -destination 'platform=iOS Simulator,id=<UDID>' \
  -derivedDataPath /tmp/MusicZoomRegression/build test
```

The artwork tests exercise SwiftUI's zoom transition and its interactive return.
They check scroll position and scrolling after a return in vertical and horizontal
lists, as well as cancellation, nested navigation, and repeated returns.

Screenshots are attached to the test result. Physical-device feel and real catalog
artwork still need device verification.

The fixture also compiles `LaunchZoom.swift` for the Home Apple Music tile.
`testHomeAppleMusicScrollDuringLaunchWithTabBar` and
`testHomeAppleMusicScrollDuringLaunchWithOverlayWindow` check both overlay paths.
The DEBUG-only `--launch-zoom-slow-test` argument extends the opening animation;
actual drag scrolling must begin while the overlay is still visible. The overlay
then fades out quickly to reveal live scroll feedback.
