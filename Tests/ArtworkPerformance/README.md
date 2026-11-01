# Artwork sizing and player presentation regression checks

This fixture compiles the production `ArtworkCache`, `SizedArtworkImage`, and
`PlayerPresentation` files. It does not require an Apple Music account.

```sh
mkdir -p /tmp/ArtworkPerformance
xcodegen generate --spec Tests/ArtworkPerformance/project.yml --project /tmp/ArtworkPerformance
xcodebuild -project /tmp/ArtworkPerformance/ArtworkPerformance.xcodeproj \
  -scheme ArtworkPerformance -destination 'platform=iOS Simulator,id=<UDID>' \
  -derivedDataPath /tmp/ArtworkPerformance/build -parallel-testing-enabled NO test
```

The unit tests cover CDN size rewriting (including query, format, and aspect
ratio), device display scale, fill/fit demand, actual output bitmap dimensions,
concurrent request coalescing, cancellation of one subscriber while another keeps
loading, and transparency after a disk-cache reload. A
2048px fixture must decode to no more than the requested 96px; this checks output
size, not an Instruments measurement of peak process memory.

The UI fixture uses the real UIKit presentation reader and chrome visibility
modifier with a native zoom full-screen cover. It checks repeated presentation
and restoration after a cancelled dismiss gesture.

For the full app, also build/install it and use `--player-appearance-demo` with
`--player-artwork-static` to inspect still artwork. Verify the artwork and controls,
open/close the queue, then swipe down to close. Repeat without the static flag for
motion artwork. Device frame timing and peak memory require device profiling.
