# Music zoom navigation regression tests

This standalone fixture compiles `SoundWalk/Views/MusicZoom.swift` and
`MusicZoomNavigation.swift` directly. Only album/catalog content is replaced.
No Apple Music account or network connection is needed.

From the repository root, choose an available simulator UDID, then run:

```sh
mkdir -p /tmp/MusicZoomRegression
xcodegen generate --spec Tests/MusicZoomNavigation/project.yml --project /tmp/MusicZoomRegression
xcodebuild -project /tmp/MusicZoomRegression/MusicZoomRegression.xcodeproj \
  -scheme MusicZoomRegression -destination 'platform=iOS Simulator,id=<UDID>' \
  -derivedDataPath /tmp/MusicZoomRegression/build test
```

The live-scroll tests use the DEBUG-only `--music-zoom-slow-test` launch argument
so the return overlay lasts three seconds. They require a real change in scroll
offset **during an interacting scroll phase while that overlay is present**.
Layout changes when a page reappears do not count. Vertical and horizontal source
lists are checked, along with cancellation, nested navigation and repeated returns.
The normal animation duration remains 0.32 seconds or less after releasing a swipe.

Screenshots are attached to the test result. Physical-device feel and real catalog
artwork still need device verification.

The fixture also compiles `LaunchZoom.swift` for the Home Apple Music tile.
`testHomeAppleMusicScrollDuringLaunchWithTabBar` and
`testHomeAppleMusicScrollDuringLaunchWithOverlayWindow` check both overlay paths.
The DEBUG-only `--launch-zoom-slow-test` argument extends the opening animation;
actual drag scrolling must begin while the overlay is still visible. The overlay
then fades out quickly to reveal live scroll feedback.
