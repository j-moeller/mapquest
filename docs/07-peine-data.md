# MapQuest – Peine data

Peine is the third bundled city. Unlike Berlin and Braunschweig, its data does
not come from OpenStreetMap: OSM's download servers (Geofabrik, Overpass) were
not reachable from the build environment, so everything is official open data.
It is built by `Tools/cities/build_city.sh` in its OSM-free mode and committed
to `App/MapQuest/Resources/Peine/`:

```bash
Tools/cities/build_city.sh --id peine --name Peine --vg250 DE_VG250.gpkg --ags 03157006 --viewshed "Marktplatz (street)@52.32030,10.23370"
```

| Data | Source | Licence | File |
|---|---|---|---|
| Town outline | BKG *Verwaltungsgebiete 1:250 000* (VG250, as of 1 January 2026), municipality 03157006, land area | Datenlizenz Deutschland – Namensnennung – 2.0 | `peine-boundary.geojson` |
| Districts | – (VG250 has none; the app lists Peine as a whole) | – | – |
| Buildings | LGLN OpenGeoData *3D-Gebäudemodelle LoD2*: every building and building part with its own ground polygon and measured height (`Tools/cities/lod2_buildings.py`) | Datenlizenz Deutschland – Namensnennung – 2.0 | `peine-buildings.sqlite.deflate` |
| Terrain | LGLN OpenGeoData *DGM1*, averaged to 25 m and resampled to a ≈ 30 m grid | Datenlizenz Deutschland – Namensnennung – 2.0 | `peine-terrain.dem` |

Attribution: © GeoBasis-DE / BKG (2026); © LGLN – Landesamt für
Geoinformation und Landesvermessung Niedersachsen (dl-de/by-2-0).

VG250 (`https://daten.gdz.bkg.bund.de/produkte/vg/vg250_ebenen_0101/aktuell/vg250_01-01.utm32s.gpkg.ebenen.zip`)
is generalised for 1:250 000: the outline is within roughly 100 m of the
cadastral boundary – good for the dashed outline, the discovered share and the
download region. Where the LGLN buckets are is described in
[docs/06](06-braunschweig-data.md#where-the-lgln-files-are).

## Pipeline

1. `Tools/cities/vg250_boundary.py`: the outline (ETRS89/UTM 32N → WGS84) and
   the outline grown by 1 km.
2. `Tools/cities/lgln_lod2.py`: the LoD2 tiles intersecting the grown outline,
   extracted with `Tools/berlin/extract_lod2.py`.
3. `Tools/cities/lod2_buildings.py`: each LoD2 footprint becomes a building
   with height source *measured*; `mapquest-import buildings --complete-inside`
   the grown outline, so the town and 1 km around it never need downloads.
   Beyond that, within the download region (2 km around the outline's bounds),
   the app completes tiles from OpenStreetMap on demand like in the other
   cities.
4. `Tools/cities/lgln_terrain.py`: the DGM1 tiles around the town → MQDEM001.

## Result (8 November 2026)

| | |
|---|---|
| Outline | 119.8 km² (official: 119.5 km²), 394 points, two parts |
| LoD2 | 102 874 footprints from 195 tiles (44 tiles around the town without buildings) |
| Buildings | 102 822 (60 536 inside the town limits), all with measured heights; mean 5.7 m; tallest: industrial structures in the south-west (up to 153 m) |
| Database | 9.8 MB, 5.0 MB compressed; 59 complete zoom-14 tiles |
| Terrain | 288 DGM1 tiles → 469 × 548 cells, 58.7–109.6 m (median 71.4 m); Marktplatz 67 m |
| Viewsheds | Marktplatz 31.5 %, Bahnhof forecourt 24.9 %, Vöhrum side street 93.1 % of the 150 m view disk; 40 m above the old town: 2 083 buildings seen, 0.51 km² visible within 724 m |

With the terrain model the line-of-sight layer's ID changes once more
(`berlin-dgm30+braunschweig-dgm30+peine-dgm30`), so it is rebuilt once after
the update.

## Sights, history, achievements and remembrance

Peine has its own game since the sight packages ([docs/09](09-sight-packages.md)):
`mapquest.peine` with three parts – `mapquest.peine.duttenstedt`,
`mapquest.peine.churches` and `mapquest.peine.remembrance` – in
`Packages/peine.sights.json`. 57 places in the town and its villages, 8 of them
places of remembrance, and 28 achievements. Duttenstedt is covered in depth:
its church of 1897/98 with the story of the Duttenstedt Altar, the former
rectory, the site of the castle of the lords of Oberg with its moat, the war
memorial and the millennium stone – and the village as it lives: the MTV sports
hall, the playgrounds Am Berge and Twieholzkamp, the Twieholz, Landbäckerei
Grete, the Bankdrückerplatz, the fire station, the Rappelkiste kindergarten,
Bad Butterberg (the Junggesellschaft's hut, where the Easter fire burns) and
Brendecke's wall art at the way in from Meerdorf. Three achievements are its
own (a thousand years of Duttenstedt, village life, the playgrounds). The
Duttenstedt part also works on its own.

| Data | Source | Licence | File (`Packages/sources/peine/`) |
|---|---|---|---|
| Sights | Curated list `Tools/capture/peine_sights.csv`. Places, positions, dates and descriptions come from Wikipedia's [list of monuments in Peine](https://de.wikipedia.org/wiki/Liste_der_Baudenkmale_in_Peine) (as of 7 January 2023, after the Niedersächsischer Denkmalatlas), the lakes and moor from OpenStreetMap. Peine has no district outlines: each sight names its village (column `district`). Duttenstedt's village places were named by a resident: positions from OpenStreetMap (OpenFreeMap tiles: named places, streets, buildings, woods), the millennium stone, the kindergarten and Bad Butterberg from the resident; Brendecke's wall art (the first building on the Meerdorf road) and the Twieholz (the wood by Twieholzweg) are inferred | CC BY-SA 4.0 / ODbL 1.0 | `peine-sights.json` |
| Entries | `Tools/capture/fetch_sight_info.py --place Peine`. The articles are listed in `peine_sight_articles.csv`; Duttenstedt's church is a section of the village article; places without an article credit the list of monuments and name a Commons photo | CC BY-SA 4.0, photos per entry | `peine-sight-info[-de].json` |
| English | No Peine article has an English version, so the English texts are written by hand – translated from the German articles, or written after the list of monuments in both languages (the builder lays them over the fetched entries field by field and leaves German history out of the English facts). Duttenstedt's village places have no article: their texts are written from local knowledge in both languages and link to OpenStreetMap (the kindergarten: the town's press release on its topping-out, 2023). Every such entry says where its text comes from (`credit`) | CC BY-SA 4.0 / MapQuest | `peine-manual.json` |
| History | Hand-checked facts `Tools/capture/peine_sight_history.csv` and German phrases `peine_sight_history_de.csv` (`fetch_sight_history.py --facts … --translations …`); the history sections of the German articles | CC0 / CC BY-SA 4.0 | `peine-sight-history[-de].json` |
| Categories | Declared under core ones for Duttenstedt: playground and kindergarten (landmark), wood (park), bakery (market), fire station (landmark), meeting place and mural (culture) | – | `peine-categories.json` |
| Eras and rulers | Two chronicles. `peine` covers the town: the lords of the castle and Gunzelin von Wolfenbüttel, the prince-bishops of Hildesheim from 1260, Prussia, Westphalia, the kings of Hanover, Prussia and the Empire, Weimar, Nazi Germany, the occupation and Lower Saxony. `braunschweiger-land` covers Essinghausen and Duttenstedt, Brunswick villages until 1974 (Amt Vechelde, then the district of Braunschweig): Duttenstedt's church of 1897 was built under the Regent of Brunswick, not the Kaiser | – | `peine-chronicle.json` |
| Achievements | Curated, English and German: milestones, churches, castles and manors, the old town, the castle hill, ore and steel, old borders, the Brunswick side, the lords of Oberg, medieval towers, timber frames, Anton van Norden, Conrad Wilhelm Hase, Gothic Revival, the town, Duttenstedt (all of it, its thousand years, village life, the playgrounds), Vöhrum and Eixe, and four eras | – | `peine-achievements.json` |
| Remembrance | Curated, English and German: Peine's Jews (the synagogue's site, the Jewish cemetery) and war and its dead (the memorials on Kastanienallee and at the steelworks, the Germania, Stederdorf, Handorf, Duttenstedt); a walk through the town | – | `peine-remembrance[-de].json` |

```bash
python3 Tools/capture/locate_sights.py Tools/capture/peine_sights.csv --cache build-sights \
    Packages/sources/peine/peine-sights.json
python3 Tools/capture/fetch_sight_info.py Packages/sources/peine/peine-sights.json \
    Packages/sources/peine/peine-sight-info.json --cache build-sights/wiki --place Peine \
    --aliases Tools/capture/peine_sights.csv --overrides Tools/capture/peine_sight_articles.csv \
    --german Packages/sources/peine/peine-sight-info-de.json
python3 Tools/capture/fetch_sight_history.py Packages/sources/peine/peine-sights.json \
    Packages/sources/peine/peine-sight-info.json Packages/sources/peine/peine-sight-history.json \
    --cache build-sights/wiki --facts Tools/capture/peine_sight_history.csv \
    --translations Tools/capture/peine_sight_history_de.csv \
    --german-info Packages/sources/peine/peine-sight-info-de.json \
    --german Packages/sources/peine/peine-sight-history-de.json
python3 Tools/packages/build_packages.py
```

Checked by `PeineSightsTests`:
- every place lies in Peine and has an entry in both languages;
- every dated place has its ruler;
- Duttenstedt's places follow Brunswick's rulers;
- every entry not taken from an article as it stands is credited, and the
  declared categories lie under core ones;
- every place of remembrance is in one chapter;
- the Duttenstedt package resolves on its own.
