# Wayfinder

An iPhone hiking app that plots where you've walked **without GPS**, to save battery and to keep working where there's no signal.

## How it works

| When | What runs | Battery cost |
|---|---|---|
| **Start** pressed | GPS for a few seconds (one fix + magnetic declination), sunrise/sunset calculated on the phone. Tracking starts right away. | Brief |
| First minute or so | One OpenStreetMap download plus about 20 terrain tiles (elevation, ~2–4 MB) in a background session (the map server often takes 30–60 s to answer). It keeps going with the screen locked, retries if a server is busy, and the map appears when it lands. | Brief |
| Hiking, app open | Step counter (motion coprocessor) + compass (magnetometer). Each pedometer update moves you along the average heading since the last update; where you've been shows as a trail of orange breadcrumbs, and the map is revealed around you and along your track (fog of war). | Very low |
| Hiking, screen locked | Nothing of ours. The coprocessor keeps counting steps; when you reopen the app, those steps are drawn as lighter, sparser breadcrumbs along your last heading. | None |
| **Hold to stop** (1.5 s) | Sensors off, track and map kept on the phone | – |

The map colours land by height, from steel-blue valleys to sand-coloured summits, with hill shading and contour lines. Places you haven't walked near are greyed and darkened (fog of war) but stay readable. Your track is orange; trails are cream dashes. The screen stays mostly dark, which saves battery on OLED iPhones. The compass sits on your position: its orange tip points to magnetic north, and the tick and beam show which way the phone faces.

Step-and-compass tracking drifts (often 5–10% of distance). Tap **I'M HERE**, drag the map so the crosshair is where you really are (a junction, a summit), then tap **SET HERE**.

Tips for accurate tracks: carry the phone upright with its top pointing where you walk, and do the figure-8 calibration when iOS asks.

## Building

Requires Xcode 26+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
xcodegen generate        # creates Wayfinder.xcodeproj from project.yml
open Wayfinder.xcodeproj
```

Set your Team and a unique bundle ID in `project.yml` (or in Xcode) to run on a device. The simulator has no compass or step counter, so tracking needs a real iPhone; launching the Debug build with `-autostart` presses Start automatically, which is handy in the simulator.

Tests: `xcodebuild test -scheme Wayfinder -destination 'platform=iOS Simulator,name=iPhone 17'` (any simulator works).

## Code map

- `Wayfinder/Core`: pure logic (projection, dead reckoning, sunrise/sunset, OSM parsing, terrain tiles, models), covered by unit tests
- `Wayfinder/Services`: GPS fix, compass, pedometer, map download, storage
- `Wayfinder/App/HikeController.swift`: Start/Stop, tracking and background gap-fill
- `Wayfinder/UI`: palette (`Theme.swift`), relief map renderer, octahedron compass, screens

Map data © OpenStreetMap contributors, via the Overpass API. Terrain: Mapzen Terrain Tiles on AWS Open Data (sources include USGS 3DEP, SRTM and others).
