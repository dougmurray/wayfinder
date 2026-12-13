# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Wayfinder is a SwiftUI iPhone app (iOS 17+, Swift 6 language mode) that tracks a hike by dead reckoning (pedometer + compass) instead of GPS, to save battery. Product intent lives in `docs/idea.md`.

## Commands

The Xcode project is **generated** by XcodeGen from `project.yml` and is git-ignored. Re-run `xcodegen generate` after adding, removing or renaming source files, or after editing `project.yml`.

```sh
xcodegen generate

# Build for simulator
xcodebuild -project Wayfinder.xcodeproj -scheme Wayfinder \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData build

# All tests (Swift Testing, in WayfinderTests/)
xcodebuild -project Wayfinder.xcodeproj -scheme Wayfinder \
  -destination 'platform=iOS Simulator,name=<any iPhone sim>' -derivedDataPath build/DerivedData test

# One suite or one test: add -only-testing
#   -only-testing:WayfinderTests/SolarCalculatorTests
#   -only-testing:WayfinderTests/SolarCalculatorTests/denverSummerSolstice()
```

No linter is configured.

Running in the simulator: the simulator has no compass or pedometer, so only Start (GPS fix + map download) and rendering can be checked there. Set a location with `xcrun simctl location <sim> set <lat>,<lon>`, grant it with `xcrun simctl privacy <sim> grant location com.example.wayfinder`, and launch with `-autostart` (DEBUG only, handled in `WayfinderApp.swift`) to press Start automatically. Saved state lives in the app container under `Library/Application Support/Wayfinder/` (`current-hike.json`, `map.json`).

## Architecture

**The battery rule shapes everything.** GPS is used only inside Start (`HikeController.runStart`), and the network only for the one map download that Start kicks off. During a hike only the pedometer (motion coprocessor) and magnetometer run, and both stop when the app goes to the background. Don't add GPS, network calls, screen-keep-awake or background modes during tracking without asking the user: these were explicit product decisions.

**Coordinates.** Everything after Start is in local meters (`MeterPoint`, x = east, y = north) from an equirectangular `LocalProjection` centred on the Start fix (`HikeSession.origin`). The offline map stores feature coordinates as `Int32` meters in that same frame, so the map and track share one coordinate system and are projected only once, at download time.

**Tracking flow (`App/HikeController.swift`).** This is the only stateful coordinator; services are thin hardware wrappers.
- Start: `LocationFixService` keeps GPS on for a few seconds to get one fix. While it's on, the gap between true and magnetic compass heading is saved as `HikeSession.declination`, because the compass alone can't give true north once GPS is off. `SolarCalculator` computes sun times offline, and **tracking begins immediately**; the map is not awaited.
- Map download (`Services/MapDownloader.swift`): overpass-api.de typically spends 30–60 s before sending, and often returns 502 (in Dec 2026 the public mirrors were all broken). So the download runs in a **background `URLSession`** (it survives the phone being locked), and the job (origin, radius, attempt) is stored in `taskDescription` so it survives a relaunch. 429/5xx errors retry with growing delays via `earliestBeginDate`. Events go to `HikeController.handleMapEvent`, which ignores maps whose origin doesn't match the current hike. `HikeSession.mapStatus` drives the "downloading" and "retry" chip. Background sessions can't send a body on download tasks, so the query goes as a GET `?data=`. `AppDelegate` passes iOS's background-events completion handler on to the downloader.
- Live: `CMPedometer.startUpdates` gives *cumulative* counts since a start date. The controller subtracts `liveBaseline` to get each new chunk of distance and moves the position along the circular-mean heading since the last update (`HeadingAverager`). Headings are magnetic; add `declination` before calling `DeadReckoning.advance`.
- Background gap: on return to the foreground, `catchUp` asks the pedometer history for steps since `lastPedometerDate` and applies them along `lastTrueHeading` as `.estimated` points.
- `TrackPoint.Source` decides drawing. The track is drawn as breadcrumbs (`MapRenderer.breadcrumbs`) spaced a fixed number of screen pixels apart, so the trail reads the same at every zoom. `.estimated` stretches get lighter, sparser crumbs, and there are no crumbs across a `.corrected` point (the "I'm here" jump).
- The hike is saved to disk (throttled), so a killed app resumes the hike from `HikeStore` at launch.

**Map data (`Core/OfflineMap.swift`).** The Overpass `out geom` response is decoded into `OverpassResponse` and turned into `OfflineMap.Feature`s by `classify(tags)`. Multipolygon relations keep only their outer rings. Features are sorted so areas draw before lines. Ways and peaks are requested with `out tags geom`, which skips node-ID lists (about 37% smaller). Relations must stay on `out geom`, because `tags` mode drops their `members`. To add a map feature type, change `OverpassQuery.make`, `classify`, `OfflineMap.Kind` and `MapRenderer.drawMap`.

**Pixel-art rendering (`UI/`).** All art is drawn at low resolution with anti-aliasing off, then scaled up by `Pixel.size` (3 pt) using `PixelImage` (`.interpolation(.none)`). Use only colours from `Palette` in `Theme.swift`.
- `MapRenderer` draws map + track into a `CGContext`. Bitmap origin is bottom-left, so north is up; use `MapViewport.screenPixel` for SwiftUI overlays.
- `PixelMapView` wraps the bitmap in `MapLayer`, an `.equatable()` view, so compass ticks only move the hiker sprite instead of re-rendering the map. Keep that equality check cheap when adding inputs.
- Sprites (the octahedron compass, hiker chevron, sun icons) are drawn pixel by pixel with `PixelCanvas`.

## Swift 6 concurrency pitfalls already hit here

- CoreMotion callbacks run on background queues. A callback closure written inside a `@MainActor` type must be marked `@Sendable`, or Swift treats it as main-actor-only and the app traps at runtime (`dispatch_assert_queue`). See `PedometerService`.
- `CLLocationManagerDelegate` methods are `nonisolated` and use `MainActor.assumeIsolated`, which works because the managers are created on main. Copy plain values out of `CLHeading`/`CLLocationManager` *before* the `assumeIsolated` closure, otherwise you get "sending risks data races" errors.
- The angle helper is `Bearing`, not `Angle`, to avoid clashing with SwiftUI's `Angle`.

## Signing

The bundle ID is `com.example.wayfinder` and `DEVELOPMENT_TEAM` is empty in `project.yml`. Set both there (not only in Xcode, since regenerating overwrites the project) to run on a device.
