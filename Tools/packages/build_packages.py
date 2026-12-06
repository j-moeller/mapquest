#!/usr/bin/env python3
"""Builds MapQuest's own sight packages (docs/09-sight-packages.md) from the build
tools' source files in Packages/sources/<city>/:

  <city>-sights.json           Tools/capture/locate_sights.py
  <city>-sight-info[-de].json  Tools/capture/fetch_sight_info.py
  <city>-sight-history[-de].json  Tools/capture/fetch_sight_history.py
  <city>-chronicle.json        eras and rulers (edited by hand; one chronicle, or {"chronicles": […]})
  <city>-categories.json       categories the city's packages declare, each under a core parent
  <city>-manual.json           hand-written entries and facts laid over the fetched ones, field by field
                               ({"entries": {id: {lang: {…}}}, "facts": {id: {year, sector, localized}}})
  <city>-achievements.json     achievements (edited by hand; title/description, de)
  <city>-remembrance[-de].json places of remembrance (edited by hand)
  <city>-stations.json         Tools/transit/build_stations.py (Berlin)

Each city becomes several packages that compose: standalone parts (its churches,
its places of remembrance with their walks, its transit, a village) and the city
package, which includes them and adds everything else. A sight may be in two
parts (Duttenstedt's church is in Peine's churches and in Duttenstedt): the same
ID is the same place. Written:

  Packages/<city>.sights.json         the city: a bundle of all its packages
  Packages/parts/<id>.sights.json     each package on its own
  App/MapQuest/Resources/Packages/    the bundles the app installs on first launch (--no-app: not)

and checks them against Packages/schema/mapquest-sights-1.schema.json.

Usage: python3 Tools/packages/build_packages.py [--version 2026.11.18] [--no-app]

A package whose content is unchanged keeps the version it has in Packages/parts.
"""
import argparse
import datetime
from collections import Counter
import json
import pathlib
import shutil

ROOT = pathlib.Path(__file__).resolve().parents[2]
SOURCES = ROOT / "Packages" / "sources"
PUBLISHER = "MapQuest"

CITIES = {
    "berlin": {
        "name": {"en": "Berlin"},
        "parts": [
            {"suffix": "churches", "title": {"en": "Berlin churches", "de": "Berliner Kirchen"},
             "summary": {"en": "Berlin's churches – from the medieval town and village churches to the cathedral – with their history, an achievement for all of them, one for the village churches and one for Schinkel's suburban churches.",
                         "de": "Berlins Kirchen – von den mittelalterlichen Stadt- und Dorfkirchen bis zum Dom – mit ihrer Geschichte, einem Erfolg für alle, einem für die Dorfkirchen und einem für Schinkels Vorstadtkirchen."},
             "categories": {"church"}, "achievements": {"churches", "village-churches", "schinkel-suburban-churches"}},
            {"suffix": "remembrance", "title": {"en": "Berlin remembers", "de": "Berlin erinnert"},
             "summary": {"en": "Berlin's memorials, memorial sites and cemeteries as a short history in chapters, with walks. Outside the game.",
                         "de": "Berlins Gedenkstätten, Mahnmale und Friedhöfe als kurze Geschichte in Kapiteln, mit Spaziergängen. Außerhalb des Spiels."},
             "remembrance": True},
            {"suffix": "transit", "title": {"en": "Berlin U-Bahn and S-Bahn", "de": "Berliner U- und S-Bahn"},
             "summary": {"en": "Every U-Bahn and S-Bahn station of Berlin to collect by going there, and an achievement for each line.",
                         "de": "Jeder U- und S-Bahnhof Berlins zum Sammeln, indem du hingehst, und ein Erfolg für jede Linie."},
             "transit": True},
        ],
        "title": {"en": "Berlin", "de": "Berlin"},
        "summary": {"en": "249 sights in all of Berlin's districts with their entries and history – who built them and who ruled then – achievements, Berlin's places of remembrance and its U-Bahn and S-Bahn.",
                    "de": "249 Sehenswürdigkeiten in allen Berliner Bezirken mit Einträgen und Geschichte – wer sie erbaute und wer damals regierte –, Erfolgen, Berlins Gedenkorten und seiner U- und S-Bahn."},
    },
    "braunschweig": {
        "name": {"en": "Braunschweig"},
        "parts": [
            {"suffix": "churches", "title": {"en": "Braunschweig churches", "de": "Braunschweiger Kirchen"},
             "summary": {"en": "Henry the Lion's cathedral, the town churches of the five boroughs and Riddagshausen abbey.",
                         "de": "Der Dom Heinrichs des Löwen, die Stadtkirchen der fünf Weichbilde und das Kloster Riddagshausen."},
             "categories": {"church"}, "achievements": {"bs-churches"}},
            {"suffix": "remembrance", "title": {"en": "Braunschweig remembers", "de": "Braunschweig erinnert"},
             "summary": {"en": "Braunschweig's places of remembrance as a short history, with a walk. Outside the game.",
                         "de": "Braunschweigs Gedenkorte als kurze Geschichte, mit einem Spaziergang. Außerhalb des Spiels."},
             "remembrance": True},
        ],
        "title": {"en": "Braunschweig", "de": "Braunschweig"},
        "summary": {"en": "Braunschweig's sights with their entries and history – from the Brunonen and Henry the Lion to Lower Saxony – achievements and places of remembrance.",
                    "de": "Braunschweigs Sehenswürdigkeiten mit Einträgen und Geschichte – von den Brunonen und Heinrich dem Löwen bis Niedersachsen –, Erfolgen und Gedenkorten."},
    },
    "peine": {
        "name": {"en": "Peine"},
        # Essinghausen and Duttenstedt were Brunswick villages until 1974: their own rulers.
        "chronicle_by_district": {"Duttenstedt": "braunschweiger-land", "Essinghausen": "braunschweiger-land"},
        # No English articles: the English texts are written by hand (peine-manual.json).
        "english_history_only_from_english": True,
        "parts": [
            {"suffix": "duttenstedt", "title": {"en": "Duttenstedt", "de": "Duttenstedt"},
             "summary": {"en": "A thousand years of Duttenstedt – its church of 1897 with the story of the Duttenstedt Altar, the old rectory, the site of the castle of the lords of Oberg, the millennium stone and the war memorial – and the village today: the bakery, the Bankdrückerplatz, the fire station, the sports hall, the playgrounds, the kindergarten, the Twieholz, Bad Butterberg and Brendecke's wall art. A Brunswick village until 1974, with its own rulers.",
                         "de": "Tausend Jahre Duttenstedt – die Kirche von 1897 mit der Geschichte des Duttenstedter Altars, das alte Pfarrhaus, die Stelle der Burg der Herren von Oberg, der Gedenkstein und das Kriegerdenkmal – und das Dorf heute: die Bäckerei, der Bankdrückerplatz, die Feuerwehr, die Sporthalle, die Spielplätze, der Kindergarten, das Twieholz, Bad Butterberg und Brendeckes Wandkunst. Bis 1974 ein braunschweigisches Dorf, mit eigenen Landesherren."},
             "districts": {"Duttenstedt"},
             "achievements": {"pe-district-duttenstedt", "pe-duttenstedt-history", "pe-duttenstedt-life", "pe-playgrounds"}},
            {"suffix": "churches", "title": {"en": "Peine churches", "de": "Peiner Kirchen"},
             "summary": {"en": "St. James's in the town and the churches and chapels of Peine's villages, from Schwicheldt's tower of 1185 to the chapel of Röhrse.",
                         "de": "St. Jakobi in der Stadt und die Kirchen und Kapellen der Peiner Dörfer, vom Schwicheldter Turm von 1185 bis zur Kapelle in Röhrse."},
             "categories": {"church"}, "achievements": {"pe-churches"}},
            {"suffix": "remembrance", "title": {"en": "Peine remembers", "de": "Peine erinnert"},
             "summary": {"en": "Peine's places of remembrance – the synagogue's site, the Jewish cemetery and the war memorials of the town and its villages – as a short history, with a walk. Outside the game.",
                         "de": "Peines Gedenkorte – die Stelle der Synagoge, der jüdische Friedhof und die Kriegerdenkmäler der Stadt und ihrer Dörfer – als kurze Geschichte, mit einem Spaziergang. Außerhalb des Spiels."},
             "remembrance": True},
        ],
        "license": ("Texts: Wikipedia (CC BY-SA 4.0) – the English ones translated from the German articles, those of "
                    "places without an article written after Wikipedia's list of monuments in Peine (CC BY-SA 4.0); "
                    "photos: Wikimedia Commons (licence per photo); facts: Wikipedia's list of monuments (after the "
                    "Niedersächsischer Denkmalatlas) and Wikidata (CC0), hand-checked; positions: the list of monuments; "
                    "achievements, chronicles and remembrance texts: MapQuest"),
        "title": {"en": "Peine", "de": "Peine"},
        "summary": {"en": "Peine and its villages: the castle hill and the old town, St. James's and the village churches, manors, old borders and the steel of the \"Peiner Träger\" – with history from Peine's castle lords and the bishops of Hildesheim to Lower Saxony, achievements and places of remembrance.",
                    "de": "Peine und seine Dörfer: Burgberg und Altstadt, St. Jakobi und die Dorfkirchen, Güter, alte Grenzen und der Stahl der „Peiner Träger“ – mit Geschichte von den Burgherren und den Hildesheimer Bischöfen bis Niedersachsen, Erfolgen und Gedenkorten."},
    },
}
REMEMBRANCE = {"memorial", "cemetery"}
LICENSE = ("Texts: Wikipedia (CC BY-SA 4.0); photos: Wikimedia Commons (licence per photo); "
           "facts: Wikidata (CC0), hand-checked; positions: OpenStreetMap (ODbL 1.0); "
           "achievements, chronicles and remembrance texts: MapQuest")


def load(path):
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else None


def bounds(city):
    """The bounding box of the city's outline (App/MapQuest/Resources/<City>/<city>-boundary.geojson)."""
    path = ROOT / "App" / "MapQuest" / "Resources" / city.capitalize() / f"{city}-boundary.geojson"
    if not path.exists():
        return None
    points = []

    def walk(value):
        if isinstance(value, list) and len(value) >= 2 and all(isinstance(v, (int, float)) for v in value[:2]):
            points.append(value)
        elif isinstance(value, list):
            for item in value:
                walk(item)

    for feature in load(path).get("features", []):
        walk(feature["geometry"]["coordinates"])
    if not points:
        return None
    return {"south": round(min(p[1] for p in points), 4), "west": round(min(p[0] for p in points), 4),
            "north": round(max(p[1] for p in points), 4), "east": round(max(p[0] for p in points), 4)}


def localized(en, de):
    """A localized text: {"en", "de"} (German left out where it is the same)."""
    if en is None and de is None:
        return None
    if de is None or de == en:
        return {"en": en}
    return {"en": en, "de": de}


def clean(d):
    return {k: v for k, v in d.items() if v not in (None, [], {}, "")}


def prune(value):
    """Without null values, at any depth (an entry without a photo has none)."""
    if isinstance(value, dict):
        return {k: prune(v) for k, v in value.items() if v is not None}
    if isinstance(value, list):
        return [prune(v) for v in value]
    return value


def facts_texts(record):
    return clean({"built": record.get("built"), "opened": record.get("opened"), "styles": record.get("styles"),
                  "architects": record.get("architects"), "commissionedBy": record.get("commissionedBy"),
                  "history": record.get("history")})


def city_content(city):
    src = SOURCES / city
    sights = load(src / f"{city}-sights.json")["sights"]
    info = {lang: (load(src / f"{city}-sight-info{suffix}.json") or {"entries": {}})["entries"]
            for lang, suffix in (("en", ""), ("de", "-de"))}
    history = {lang: (load(src / f"{city}-sight-history{suffix}.json") or {"entries": {}})["entries"]
               for lang, suffix in (("en", ""), ("de", "-de"))}
    chronicle_file = load(src / f"{city}-chronicle.json")
    chronicles = (chronicle_file.get("chronicles") if chronicle_file and "chronicles" in chronicle_file
                  else [chronicle_file] if chronicle_file else [])
    manual = load(src / f"{city}-manual.json") or {}
    categories = (load(src / f"{city}-categories.json") or {"categories": []})["categories"]
    by_district = CITIES[city].get("chronicle_by_district", {})
    achievements = (load(src / f"{city}-achievements.json") or {"achievements": []})["achievements"]
    remembrance = {lang: load(src / f"{city}-remembrance{suffix}.json") for lang, suffix in (("en", ""), ("de", "-de"))}
    stations = load(src / f"{city}-stations.json")

    # Entries credited to the same article (a list of monuments, a village's article) are not
    # about it: the article's Wikidata item is not the place's (else they would all be merged).
    shared = {title for title, n in Counter(e["title"] for e in info["en"].values()).items() if n > 1}
    english_history_only = CITIES[city].get("english_history_only_from_english", False)
    items = {}
    for s in sights:
        en = history["en"].get(s["id"])
        de = history["de"].get(s["id"])
        own_article = info["en"].get(s["id"], {}).get("title") not in shared
        if en and not own_article:
            en = {**en, "wikidata": None}
        sight = {
            "id": s["id"], "name": s["name"], "names": {"en": s["nameEn"]} if s.get("nameEn") else None,
            "category": s["category"], "latitude": s["latitude"], "longitude": s["longitude"],
            "radius": s.get("radius"), "district": s.get("district"),
        }
        if en and en.get("wikidata"):
            sight["wikidata"] = en["wikidata"].rsplit("/", 1)[-1]
        if s.get("district") in by_district:
            sight["chronicle"] = by_district[s["district"]]
        entry = {lang: prune(info[lang][s["id"]]) for lang in ("en", "de") if s["id"] in info[lang]}
        # The English facts' history is from the article of the English entry: German where there is no
        # English article. Cities that write their English by hand leave it out unless written.
        german_in_english = entry.get("en", {}).get("language") == "de"
        # Hand-written entries, field by field over the fetched ones (text, title, …).
        for lang, fields in manual.get("entries", {}).get(s["id"], {}).items():
            entry[lang] = {**entry.get(lang, {}), **fields}
        for lang, fields in entry.items():
            if not fields.get("text"):
                raise SystemExit(f"{city}: {s['id']} has no {lang} text (write it in {city}-manual.json)")
        if entry:
            sight["entry"] = entry
        facts = None
        if en:
            localized_facts = {"en": facts_texts(en)}
            if english_history_only and german_in_english:
                localized_facts["en"].pop("history", None)
            if de:
                localized_facts["de"] = facts_texts(de)
            facts = {"year": en.get("year"), "sector": en.get("sector"), "wikidata": en.get("wikidata"),
                     "localized": localized_facts}
        extra = manual.get("facts", {}).get(s["id"])
        if extra:
            facts = facts or {"localized": {}}
            facts.update({k: v for k, v in extra.items() if k != "localized"})
            for lang, fields in extra.get("localized", {}).items():
                facts["localized"][lang] = {**facts["localized"].get(lang, {}), **fields}
        if facts:
            facts["localized"] = {k: clean(prune(v)) for k, v in facts["localized"].items() if v}
            facts["localized"] = {k: v for k, v in facts["localized"].items() if v}
            sight["facts"] = clean(facts)
        items[s["id"]] = clean(sight)
    unknown = set(manual.get("entries", {})) | set(manual.get("facts", {}))
    unknown -= set(items)
    if unknown:
        raise SystemExit(f"{city}-manual.json names sights that are not in the list: {', '.join(sorted(unknown))}")

    def achievement(a):
        de = a.get("de") or {}
        return {"id": a["id"], "group": a["group"], "symbol": a["symbol"],
                "title": localized(a["title"], de.get("title")),
                "description": localized(a["description"], de.get("description")), "rule": a["rule"]}

    guide = None
    if remembrance["en"]:
        german = {c["id"]: c for c in (remembrance["de"] or {}).get("chapters", [])}
        german_tours = {t["id"]: t for t in (remembrance["de"] or {}).get("tours", [])}
        chapters = []
        for c in remembrance["en"]["chapters"]:
            g = german.get(c["id"], {})
            places = []
            g_places = {p["sight"]: p for p in g.get("places", [])}
            for p in c["places"]:
                places.append({"sight": p["sight"], "remembers": localized(p["remembers"], g_places.get(p["sight"], {}).get("remembers"))})
            chapters.append(clean({"id": c["id"], "title": localized(c["title"], g.get("title")),
                                   "years": localized(c.get("years") or None, g.get("years") or None),
                                   "text": localized(c["text"], g.get("text")), "places": places}))
        tours = []
        for t in remembrance["en"].get("tours", []):
            g = german_tours.get(t["id"], {})
            tours.append({"id": t["id"], "title": localized(t["title"], g.get("title")),
                          "text": localized(t["text"], g.get("text")), "stops": t["stops"]})
        guide = {"chapters": chapters, "tours": tours}

    transit = None
    if stations:
        transit = {
            "lines": stations["lines"],
            "stations": [clean({"id": s["id"], "name": s["name"], "names": {"en": s["nameEn"]} if s.get("nameEn") else None,
                                "system": s["system"], "lines": s["lines"], "latitude": s["latitude"],
                                "longitude": s["longitude"], "radius": s.get("radius"), "district": s.get("district")})
                         for s in stations["stations"]],
        }
    return items, [achievement(a) for a in achievements], chronicles, guide, transit, categories


def package(pid, version, title, summary, region, chronicles, sights=None, achievements=None, includes=None,
            remembrance=None, transit=None, license=LICENSE, categories=None):
    return clean({
        "id": pid, "version": version, "title": title, "summary": summary, "publisher": PUBLISHER,
        "license": license, "language": "de", "region": region, "includes": includes,
        "categories": [c for c in categories or [] if any(s["category"] == c["id"] for s in sights or [])] or None,
        "chronicles": chronicles if chronicles and sights else None,
        "sights": sights, "achievements": achievements, "remembrance": remembrance, "transit": transit,
    })


def write(path, packages):
    path.parent.mkdir(parents=True, exist_ok=True)
    if len(packages) == 1:
        document = {"format": "mapquest-sights", "formatVersion": 1, **packages[0]}
    else:
        document = {"format": "mapquest-sights", "formatVersion": 1, "packages": packages}
    path.write_text(json.dumps(document, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")


def check_schema(paths):
    """Checks the written files against Packages/schema/mapquest-sights-1.schema.json (if jsonschema is installed)."""
    try:
        import jsonschema
    except ImportError:
        print("schema: not checked (pip install jsonschema)")
        return True
    schema = json.loads((ROOT / "Packages" / "schema" / "mapquest-sights-1.schema.json").read_text(encoding="utf-8"))
    validator = jsonschema.Draft202012Validator(schema)
    valid = True
    for path in paths:
        error = jsonschema.exceptions.best_match(validator.iter_errors(json.loads(path.read_text(encoding="utf-8"))))
        if error is not None:
            valid = False
            print(f"schema: {path.relative_to(ROOT)}: {'/'.join(map(str, error.absolute_path))}: {error.message}")
    if valid:
        print(f"schema: {len(paths)} files valid")
    return valid


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--version", default=datetime.date.today().strftime("%Y.%m.%d"))
    parser.add_argument("--no-app", action="store_true", help="do not copy the bundles into the app")
    args = parser.parse_args()
    app = ROOT / "App" / "MapQuest" / "Resources" / "Packages"
    for city, config in CITIES.items():
        sights, achievements, chronicles, guide, transit, categories = city_content(city)
        region = clean({"id": city, "name": config["name"], "bounds": bounds(city)})
        taken_sights, taken_achievements, packages = set(), set(), []
        for part in config["parts"]:
            pid = f"mapquest.{city}.{part['suffix']}"
            if part.get("remembrance"):
                members = [s for s in sights.values() if s["category"] in REMEMBRANCE]
            elif part.get("districts"):
                members = [s for s in sights.values() if s.get("district") in part["districts"]]
            else:
                members = [s for s in sights.values() if s["category"] in part.get("categories", set())]
            if part.get("transit"):
                own = [a for a in achievements if a["group"] == "lines" or a["rule"].get("places") == "stations"
                       or a["rule"].get("line") or a["rule"].get("system")]
            else:
                own = [a for a in achievements if a["id"] in part.get("achievements", set())]
            taken_sights |= {s["id"] for s in members}
            taken_achievements |= {a["id"] for a in own}
            packages.append(package(pid, args.version, part["title"], part["summary"], region, chronicles,
                                    sights=members or None, achievements=own or None,
                                    remembrance=guide if part.get("remembrance") else None,
                                    transit=transit if part.get("transit") else None,
                                    license=config.get("license", LICENSE), categories=categories))
        main_package = package(
            f"mapquest.{city}", args.version, config["title"], config["summary"], region, chronicles,
            sights=[s for s in sights.values() if s["id"] not in taken_sights],
            achievements=[a for a in achievements if a["id"] not in taken_achievements],
            includes=[p["id"] for p in packages], license=config.get("license", LICENSE), categories=categories,
        )
        packages.insert(0, main_package)
        # A package whose content did not change keeps its version (installed copies stay current).
        for p in packages:
            previous = load(ROOT / "Packages" / "parts" / f"{p['id']}.sights.json")
            if previous and {**previous, "version": None, "format": None, "formatVersion": None} == \
                    {**p, "version": None, "format": None, "formatVersion": None}:
                p["version"] = previous["version"]
        write(ROOT / "Packages" / f"{city}.sights.json", packages)
        for p in packages:
            write(ROOT / "Packages" / "parts" / f"{p['id']}.sights.json", [p])
        if not args.no_app:
            app.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / "Packages" / f"{city}.sights.json", app / f"{city}.sights.json")
        counts = ", ".join(f"{p['id']}: {len(p.get('sights', []))} sights, {len(p.get('achievements', []))} achievements"
                           for p in packages)
        print(f"{city}: {counts}")
    written = sorted((ROOT / "Packages").glob("*.sights.json")) + sorted((ROOT / "Packages" / "parts").glob("*.sights.json"))
    if not check_schema(written):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
