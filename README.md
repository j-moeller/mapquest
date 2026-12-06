# MapQuest

MapQuest is an iPhone app that combines a classic map with a *fog of war*:
you only see the parts of the world you have actually been to. Everything
else stays visibly darker until you go there. It works everywhere, on a map
without labels or icons, drawn on the phone from OpenStreetMap data
(OpenFreeMap vector tiles, cached for offline use) – only city and district
names are written, above the fog. Berlin, Braunschweig and Peine
additionally have bundled 3D building and terrain data for the line-of-sight
reveal.

The app has four major components:

| Component | Responsibility |
|---|---|
| **Location tracking** | Records the position about once per second in a compact track (≈ 6 bytes per fix); the positions that reveal new parts of the map drive the fog of war |
| **Discovered area** | Turns stored positions into discovered-area polygons, merges adjacent areas into regions, keeps disconnected areas apart; it is a cache that can always be rebuilt from the positions |
| **Capture** | 184 Berlin sights (all districts, the outer ones too), 55 in Braunschweig and 57 in Peine and its villages (Duttenstedt in depth, down to its playgrounds and bakery) – each city with its own entries, history (Braunschweig from the Brunonen and Henry the Lion to Lower Saxony; Peine from its castle lords and the bishops of Hildesheim, Duttenstedt as the Brunswick village it was), achievements and places of remembrance, shown where you are – show as a question mark within about 300 m, are discovered once you have been there (the radius view covers them) and captured when you photograph them from where you can see them (or, where you can't get closer, from within about 100 m); 343 U-Bahn and S-Bahn stations are collected just by going there: animations, a list of all sights, badges on the map and gems in 3D; 102 achievements (eras, architects, districts, collections, stories, lines, clubs and stages). Places of remembrance (memorials, memorial sites, cemeteries) are not part of the game: never captured or celebrated, in no achievement, their entries open to all, told in a tab of their own as a short history with walks |
| **Sight packages** | The sights, their entries and history, achievements, places of remembrance and stations are not part of the app: they come from **sight packages**, JSON files (`.sights.json`) the app installs – from MapQuest or anyone else, added from a file or a link, removed in the menu. Packages compose (Berlin includes Berlin's churches, its places of remembrance and its transit, each also a package of its own) and may overlap: the same place is one sight, captured once; packages can add categories under the shared ones and bring their own achievements ([docs/09](docs/09-sight-packages.md)). MapQuest's Berlin and Braunschweig packages come with the app |
| **Languages** | English and German (menu › Language: System, English, Deutsch), switched at once; names keep their German original next to the English one ("Brandenburg Gate · Brandenburger Tor", "Hauptbahnhof · Central Station"); entries, history, achievements and the remembrance guide in both languages ([docs/08](docs/08-localization.md)) |
| **Map display** | 2D: a label-free base map with a black fog (80 %, blurred map underneath) drawn into it, the discovered area cut out; finished map pieces and drawn tiles are cached (memory and disk) and the next zoom levels prepared in the background, so zooming in and out does not wait. 3D: buildings that block the view; seen buildings are revealed |

## How it works

1. **Tracking** – `LocationTracker` receives every Core Location fix (also in
   the background). Every fix goes into the **track** (delta-encoded segments,
   ≈ 6 bytes per fix: ≈ 15 MB per year for two hours a day, ≈ 190 MB around
   the clock). A **coverage sampler** picks the few fixes that matter for the
   area – about one per 10 m of movement, none while standing still – and the
   `LocationRecorder` asks every discovery layer how much *new* area they
   reveal; fixes revealing ≥ 10 % (or ≥ 2 000 m²), or filling a gap enclosed by
   discovered area, become key samples.
2. **Storage** – one SQLite database per data source holds the location
   samples (lat, lon, altitude, accuracies, timestamp, tile key) *and* the
   discovered area. Everything goes through the `MapQuestDataStore`
   protocol, so a remote store or another user's database can replace it.
3. **Discovered area** – a `DiscoveryEngine` per layer merges the revealed
   area into polygons (Clipper2, integer Web Mercator coordinates), clipped
   into 372 m tiles, and tracks connected **regions**: adjacent areas merge,
   disconnected ones (another district, another city) stay separate. Layers
   are caches and can be rebuilt from the samples at any time.
   * **Radius (2D)**: a 50 m circle per sample.
   * **Line of sight (3D)**: 720-ray casting against OpenStreetMap buildings;
     buildings you see are discovered and hide what is behind them; higher
     viewpoints see over lower roofs and further. Where no building data is
     available yet (a new city, offline), the radius circle – the default
     map – is used instead.
   * **When building data arrives** (downloaded, or a newer bundled dataset),
     exactly the areas whose view it can change are recomputed from the
     stored positions; everything else stays cached
     ([docs/05](docs/05-cache-invalidation.md)).
4. **Maps** – 2D: map tiles drawn on the phone from cached OpenStreetMap
   vector data, without labels, with the fog drawn into them
   piece by piece inside MapKit's own rendering (80 % black, blurred map
   underneath, soft edges), so the fog cannot glide over the map; city and
   district names above the fog. 3D: SceneKit city model, buildings coloured
   by discovery, fogged map on the ground.

## Screenshots

App Store-style approximations (1290 × 2796): the map is drawn by the app's own
renderer from OpenStreetMap data, with the fog of war over the area the demo
explorer discovered; names, history, achievements and the remembrance guide come
from the bundled data. The screens themselves are HTML mock-ups of the SwiftUI
views (Inter and Material Symbols standing in for SF Pro and SF Symbols, an
illustration for the entry photo), so take the store's screenshots from the
simulator. `Tools/screenshots/make_screenshots.sh` makes them again.

<p>
<img src="docs/screenshots/01-map.jpg" width="200" alt="The map with the fog of war">
<img src="docs/screenshots/02-discovered.jpg" width="200" alt="A sight discovered">
<img src="docs/screenshots/03-entry.jpg" width="200" alt="A sight's entry">
<img src="docs/screenshots/04-history.jpg" width="200" alt="Its history">
<img src="docs/screenshots/05-timeline.jpg" width="200" alt="Sights through time">
<img src="docs/screenshots/06-achievements.jpg" width="200" alt="Achievements">
<img src="docs/screenshots/07-lines.jpg" width="200" alt="A U-Bahn line">
<img src="docs/screenshots/08-remembrance.jpg" width="200" alt="Places of remembrance">
<img src="docs/screenshots/09-deutsch.jpg" width="200" alt="The menu in German">
</p>

## Using the app

* First launch explains the purpose and asks for location access; upgrading
  to *Always* keeps discovering in the background.
* **The main screen** is the map: the menu button at the top right and, at
  the bottom, your number of captures (opens the sights, achievements and
  places of remembrance) and the button that starts and pauses tracking.
  When the map shows something other than everything discovered (a heatmap,
  the line of sight, a week…), a note at the top left says so; tap it to
  change it.
* **Record and stop**: the button at the bottom right starts recording (a red
  record symbol) and, while recording, shows a stop square with the time so far.
  Stopping a recording of at least two minutes shows what it brought – distance
  walked, area uncovered (the layer on the map), sights found and captured, and
  up to three of the photos taken – until you tap anywhere – and *Diff area*:
  the map with the area the recording uncovered highlighted in green; the
  switch at the top left shows everything discovered with the new area
  highlighted, or only the new area. Every recording is kept (menu ›
  *Recordings*). While recording,
  the lock screen (and the Dynamic Island) shows the time recorded, distance
  walked, area uncovered and sights found and captured so far – a Live
  Activity that keeps counting with the phone locked.
* **The menu**: *Map view* (2D map or 3D scene, fog of war or heatmap,
  *Radius / Line of sight*, *All time / Day / Week / Month / Year* with ‹ ›
  to step through periods and *Show today*, the map style), *Map icons* (show
  or hide U-Bahn and S-Bahn stations, captured, discovered and not yet
  discovered sights, the question marks, each kind of sight and places of
  remembrance on both maps) and *Statistics*
  (discovered area per layer, share of the current city, regions, positions,
  cities and districts; distance walked today, this week and all time;
  distance travelled and walked, time recorded and active days of the period shown;
  sights, stations and achievements); then *Recording*, *Recordings* (every
  recording by month with its distance, area uncovered, sights and photos; each
  with its diff area and everything that happened in it, in order – those from
  before recordings were kept are recovered from the track by time and place),
  *Data source*,
  *Sight packages* (the installed packages by city – what each brings, what it
  builds on, notes; add one from a file or a link, or one that comes with the
  app; share or remove it), *Discovered area*, *Building data*, *Map data*,
  *Export and import* (everything of a data source – positions, track,
  captures, photos, recordings, settings, the sight packages – as one ZIP file,
  and back; older exports without recordings get theirs recovered from the
  track), the developer's *Debug
  settings* and deleting all data – each its own page. *Language* switches
  between the system's language, English and German.
* **Sights**: come within about 300 m of one of 184 Berlin sights – from
  palaces to Berghain – and a question mark marks it on your map; walk up to it
  until the circles of the radius view cover it, and it is discovered, with an
  animation (tap to skip): it appears on your map and unlocks its entry. **Photograph it** from where you can see it (the entry's
  *Take a photo*, or within about 150 m) to **capture** it. Can't get any
  closer – a fence, private ground, water? Within about 100 m the locked entry
  offers *Capture it from here*: the photo discovers and captures it at once. The capture
  counts for achievements, and every photo you take of it is kept – in its
  entry, in *Menu › Photos*, and (unless switched off) in the iPhone's Photos. **Places of
  remembrance** – memorials, memorial sites and cemeteries – are not part of
  the game: nothing to capture, no achievements, no celebration (a visit
  brings a quiet note), and their entries are open to everyone. The entry has a photorealistic 3D view
  (Apple's 3D city model, where available) or its photo, description and
  history (from Wikipedia and Wikimedia Commons), with its place in Berlin's
  history: when it was built and opened, its style, its architects, who
  commissioned it, who ruled Berlin then and in which era. The captures at
  the bottom of the map open three tabs: **Sights**, nearest first or
  *Through time* (by year, in Berlin's eras) – captured ones in orange, the
  others in grey, places of remembrance plainly in their year, marked as not
  part of the game; tap one to see it on the map. **Stations**: the 343 U-Bahn and S-Bahn stations are
  collected just by going there (walking past, or riding through above
  ground) – small blue "U" and green "S" signs on the map, a notice for each.
  **Achievements** (102; filter *All / Completed / Started / Not started*):
  every station of a line (U1–U9, every
  S-Bahn line, the Ringbahn), every church,
  fountain, market or museum; everything from an era; the works of Schinkel,
  Knobelsdorff or Blankenstein; every sight of a district; themed walks such
  as Museum Island, the Wall or Spy City; and milestones. Each shows what is
  missing and the nearest sight to go for next; a capture that completes one
  says so in its animation. Captured sights are golden badges on the map and golden buildings
  with floating gems in 3D. *Debug › Show all sights* marks the uncaptured
  ones too. **Remembrance**, the third tab, is outside the game: a short
  history in chapters (the murder of Europe's Jews, terror and resistance,
  war and its dead, division and dictatorship, places of rest), each with the
  places that remember it and what they remember, and walks between them
  (stops in order, the distance, the first stop on the map). No counts, no
  progress, nothing to collect.
* **Data source** (menu): *My discoveries*, *Sandbox (testing)*, the
  view-only *Demo explorer*, or a **remote account** on a MapQuest server
  backed by PostgreSQL. **Discovered area** rebuilds the layers; **Building
  data** shows which explored areas have bundled, downloaded or no building
  data, turns automatic OpenStreetMap downloads on or off, and downloads
  missing data for areas that were computed with the default map.
* **Debug settings** (menu › Developer) open
  as a panel over the map, which stays visible and usable while tuning
  everything on the fly: fog opacity (up to 100 %), blur under the fog,
  soft fog edges and the base map style (streets, light, dark),
  radius, rays and sight distances of the line of sight, terrain on/off,
  recording thresholds. *Long-press the 2D map* (or "Place a test position
  here") to record a test position with a chosen eye height – e.g. 120 m to
  try the "high point" behaviour without climbing a tower. Use the *Sandbox*
  data source for experiments.

## Getting started

Requirements: Xcode 15 or newer (iOS 17 SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
```

Once, put your signing settings in a local file that `xcodegen generate` never
touches (git-ignored), then fill in your team ID and bundle ID prefix:

```bash
cp App/Config/Local.xcconfig.example App/Config/Local.xcconfig
```

```bash
xcodegen generate
```

```bash
open MapQuest.xcodeproj
```

The project is generated from `project.yml` and is not committed: run
`xcodegen generate` again after pulling changes that add or remove files, and
keep settings in `project.yml` or `Local.xcconfig` rather than in Xcode, where
they would be lost. Then run on an iPhone or in the Simulator. The scheme
simulates no location; while the app runs, Xcode's *Debug › Simulate
Location* can replay a walk from the Brandenburger Tor to Alexanderplatz
(`App/Simulation/BerlinWalk.gpx`).

The platform-independent core can be built and tested without Xcode, also on Linux:

```bash
cd MapQuestKit && swift test
```

The repository has no hosted CI. Before a release, check on a Mac:

```bash
xcodebuild build -project MapQuest.xcodeproj -scheme MapQuest -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

```bash
Tools/check_bundle.sh
```

The UI smoke test (`App/MapQuestUITests`, iPhone 13 mini) runs from Xcode
(*Product › Test*); the remote-store tests need a running server
([docs/04](docs/04-remote-store.md)). The bundled city data is rebuilt with
`Tools/berlin/build_buildings.sh` and `Tools/cities/build_city.sh`; the sight
packages with `python3 Tools/packages/build_packages.py` (docs/09).

## Repository layout

| Path | Contents |
|---|---|
| `MapQuestKit/` | Swift package: data model, SQLite store, Clipper2 polygon engine, discovery |
| `App/MapQuest/` | The iOS app (SwiftUI, MapKit, Core Location) |
| `App/Simulation/` | GPX walks for the iOS Simulator |
| `Packages/` | Sight packages: MapQuest's Berlin and Braunschweig packages (`*.sights.json`, each part in `parts/`), their sources (`sources/<city>/`), the JSON Schema (`schema/`) and an example third-party package (`examples/`) |
| `Tools/` | Data preparation scripts (Berlin and Lower Saxony city data, sights, transit, sight packages – `Tools/packages/build_packages.py` –, app icon), App Store mock-ups (`Tools/screenshots`) |
| `Server/` | Remote store: PostgreSQL schema and reference REST server |
| `docs/` | Literature review, architecture, data sources |
| `project.yml` | XcodeGen project specification |

## Documentation

* [Literature review and design decisions](docs/01-literature-review.md)
* [Architecture](docs/02-architecture.md)
* [Berlin data](docs/03-berlin-data.md)
* [Remote store (PostgreSQL)](docs/04-remote-store.md)
* [Cache invalidation when map data improves](docs/05-cache-invalidation.md)
* [Braunschweig data](docs/06-braunschweig-data.md)
* [Peine data](docs/07-peine-data.md)
* [Languages: English and German](docs/08-localization.md)
* [Sight packages: the format, composition and overlap](docs/09-sight-packages.md)

## Status

- [x] Literature review
- [x] Data model (location data) for 2D + 3D
- [x] Location data component and discovered-area component (2D)
- [x] 2D map presentation
- [x] Berlin 2D data
- [x] Location data component and discovered-area component (3D)
- [x] 3D map presentation
- [x] Berlin 3D data (bundled database, `Tools/berlin/build_buildings.sh`)
- [x] Cache invalidation when building data improves (docs/05)
- [x] Continuous 1 Hz track, coverage sampling, time-based views, heatmap
- [x] Braunschweig as a second city (docs/06)
- [x] Fog of war everywhere; 3D data downloads only around the bundled cities
- [x] Peine as a third city, from official data only (docs/07)
- [x] Capture component: Berlin sights captured by uncovering them
- [x] Sight packages: sights and everything about them as installable, composable JSON packages (docs/09)
- [x] Peine and its villages as a third game, Duttenstedt with a package of its own (docs/07)

## Known limitations and next steps

* **Terrain** comes from Berlin's official 1 m terrain model at ≈ 30 m
  resolution (Braunschweig and Peine: LGLN DGM1); elsewhere positions count
  as street level.
* **Building heights** come from Berlin's LoD2 models where they match an OSM
  footprint, otherwise from OSM tags or estimates.
* **Remote store**: PostgreSQL behind a small REST API works for viewing
  and recording, but recording needs a connection for every stored
  position; offline-first sync is the next step (see docs/04).
* The discovered area of a data source is loaded into memory completely,
  which is fine for a city; a world-scale dataset would need viewport-based
  loading.
* **Timeline**: samples and pieces carry timestamps; a timeline view
  (replaying samples through the engines) is a natural next feature.
* SceneKit was used for its built-in camera control; the mesh generation is
  renderer-independent if a move to RealityKit is wanted.
