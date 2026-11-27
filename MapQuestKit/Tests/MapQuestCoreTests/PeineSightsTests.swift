import Foundation
import XCTest
@testable import MapQuestCore

/// Peine's sights, entries, history, achievements and places of remembrance – and
/// Duttenstedt, a Brunswick village until 1974, with rulers of its own.
final class PeineSightsTests: XCTestCase {
    override func tearDown() {
        Localization.language = .en
        super.tearDown()
    }

    private var library: SightLibrary { get throws { try TestPackages.peine() } }

    static let villages: Set<String> = [
        "Kernstadt", "Berkum", "Dungelbeck", "Duttenstedt", "Eixe", "Essinghausen", "Handorf", "Röhrse", "Rosenthal",
        "Schmedenstedt", "Schwicheldt", "Stederdorf", "Vöhrum", "Wendesse", "Woltorf",
    ]

    func testSights() throws {
        let catalog = try library.catalog
        XCTAssertEqual(catalog.count, 57)
        let town = try GeoJSON.playArea(named: "Peine", from: Data(contentsOf: BraunschweigDataTests.root.appendingPathComponent("Peine/peine-boundary.geojson")))
        for sight in catalog.sights {
            XCTAssertTrue(town.contains(sight.coordinate), "\(sight.id) lies in Peine")
            XCTAssertTrue(Self.villages.contains(sight.district ?? ""), "\(sight.id): \(sight.district ?? "no district")")
            XCTAssertTrue((15...200).contains(sight.radius), sight.id)
        }
        let others = try TestPackages.library("berlin", "braunschweig").catalog.sights.map(\.id)
        XCTAssertTrue(Set(catalog.sights.map(\.id)).isDisjoint(with: others), "IDs are unique across cities")
        XCTAssertEqual(catalog.sights.filter { $0.district == "Duttenstedt" }.map(\.id).sorted(),
                       ["bad-butterberg", "bankdrueckerplatz", "brendeckes-wandkunst", "burg-duttenstedt", "feuerwehr-duttenstedt",
                        "gedenkstein-1000-jahre-duttenstedt", "johanniskirche-duttenstedt", "kita-rappelkiste", "kriegerdenkmal-duttenstedt",
                        "landbaeckerei-grete", "mtv-sporthalle-duttenstedt", "pfarrhaus-duttenstedt", "spielplatz-am-berge",
                        "spielplatz-twieholzkamp", "twieholz"])
        let church = try XCTUnwrap(catalog["johanniskirche-duttenstedt"])
        XCTAssertEqual(church.category, .church)
        XCTAssertEqual(church.latitude, 52.344985, accuracy: 0.0001)
        XCTAssertEqual(church.name, "St. John's Church")
        XCTAssertEqual(church.otherName, "St.-Johannis-Kirche")
        XCTAssertEqual(catalog.sights.filter(\.isPlaceOfRemembrance).count, 8)
    }

    func testEntriesInBothLanguages() throws {
        let english = try library.infos(.en)
        let german = try library.infos(.de)
        for sight in try library.catalog.sights {
            let en = try XCTUnwrap(english[sight.id], sight.id)
            let de = try XCTUnwrap(german[sight.id], sight.id)
            XCTAssertEqual(en.language, "en", "\(sight.id): written in English (Wikipedia has no English articles)")
            XCTAssertEqual(de.language, "de", sight.id)
            XCTAssertGreaterThan(en.text.count, 60, sight.id)
            XCTAssertGreaterThan(de.text.count, 60, sight.id)
            XCTAssertNotEqual(en.text, de.text, sight.id)
            let host = en.url.host ?? ""
            XCTAssertTrue(["wikipedia.org", "openstreetmap.org", "peine.de"].contains { host.hasSuffix($0) }, "\(sight.id): links its source")
            // Texts not taken from a Wikipedia article as they stand say where they come from: every English one
            // (translated, after the list of monuments, or written from local knowledge), and German ones not from an article.
            XCTAssertNotNil(en.credit, "\(sight.id): written for MapQuest, credited")
            if !host.hasSuffix("wikipedia.org") || de.url.fragment != nil {
                XCTAssertNotNil(de.credit, sight.id)
            }
        }
        // Duttenstedt's village places, written from local knowledge, and the places only the list of monuments describes.
        XCTAssertTrue(english["bad-butterberg"]?.text.contains("Easter") ?? false)
        XCTAssertTrue(german["bad-butterberg"]?.text.contains("Osterfeuer") ?? false)
        XCTAssertTrue(english["bad-butterberg"]?.credit?.contains("local knowledge") ?? false)
        XCTAssertEqual(english["bad-butterberg"]?.linkTitle, "Show on OpenStreetMap")
        XCTAssertEqual(german["bad-butterberg"]?.credit?.contains("CC BY-SA"), false, "no Wikipedia licence for MapQuest's own text")
        XCTAssertTrue(german["pfarrhaus-duttenstedt"]?.credit?.contains("Liste der Baudenkmale") ?? false)
        XCTAssertNotNil(english["feuerwehr-duttenstedt"]?.image, "the fire station's photo from Commons")
        XCTAssertTrue(german["johanniskirche-duttenstedt"]?.text.contains("Duttenstedter Altar") ?? false)
        XCTAssertTrue(english["johanniskirche-duttenstedt"]?.text.contains("Herzog Anton Ulrich Museum") ?? false)
        XCTAssertTrue(english["johanniskirche-duttenstedt"]?.image?.page.absoluteString.contains("Duttenstedt") ?? false)
        XCTAssertEqual(english["kriegerdenkmal-duttenstedt"]?.url.fragment, "Duttenstedt", "the list's section")
        XCTAssertNil(english["grenzsteine-1815"]?.image, "no photo rather than the list's plaque")
    }

    func testHistoryAndRulers() throws {
        let histories = try library.histories(.en)
        // Peine town: Hildesheim, Hanover, Prussia.
        XCTAssertEqual(histories["burg-peine"]?.context?.era.id, "pe-lordship")
        XCTAssertEqual(histories["stadtwache-peine"]?.context?.ruler?.name, "Prince-bishops of Hildesheim")
        XCTAssertEqual(histories["gut-rosenthal"]?.context?.ruler?.name, "George V")
        XCTAssertEqual(histories["gut-rosenthal"]?.architects, ["Christian Heinrich Tramm"])
        XCTAssertEqual(histories["altes-rathaus-peine"]?.context?.era.id, "pe-empire")
        XCTAssertEqual(histories["jakobikirche-peine"]?.context?.ruler?.name, "Wilhelm II")
        XCTAssertEqual(histories["jakobikirche-peine"]?.styles, ["Gothic Revival"])
        // Duttenstedt and Essinghausen: Brunswick until 1974 – the church of 1897 under the regent, not the Kaiser.
        let church = try XCTUnwrap(histories["johanniskirche-duttenstedt"])
        XCTAssertEqual(church.year, 1897)
        XCTAssertEqual(church.context?.era.id, "bsl-duchy")
        XCTAssertEqual(church.context?.ruler?.name, "Albert of Prussia")
        XCTAssertEqual(histories["grenzsteine-1815"]?.context?.era.id, "bsl-duchy")
        XCTAssertTrue(church.history?.contains("973") ?? false)
        for (id, history) in histories.entries {
            if history.year != nil { XCTAssertNotNil(history.context?.ruler, "\(id): a ruler in \(history.year!)") }
            // English history only where it is written in English.
            if let text = history.history {
                XCTAssertNil(text.range(of: #"\b(der|die|und|wurde)\b"#, options: .regularExpression), "\(id): German in the English history")
            }
        }
        Localization.language = .de
        let german = try library.histories(.de)
        XCTAssertEqual(german["johanniskirche-duttenstedt"]?.context?.ruler?.name, "Albrecht von Preußen")
        XCTAssertEqual(german["johanniskirche-duttenstedt"]?.styles, ["Neugotik"])
        XCTAssertEqual(german["burg-duttenstedt"]?.history?.contains("Oberg"), true)
    }

    func testChronicles() throws {
        for id in ["peine", "braunschweiger-land"] {
            let chronicle = try TestPackages.chronicle(id)
            XCTAssertEqual(chronicle.eras.map(\.start), chronicle.eras.map(\.start).sorted(), id)
            for era in chronicle.eras {
                let rulers = chronicle.rulers.filter { $0.era == era.id }
                XCTAssertFalse(rulers.isEmpty, "\(id): \(era.id) has rulers")
                XCTAssertEqual(rulers.map(\.start), rulers.map(\.start).sorted(), era.id)
                XCTAssertGreaterThanOrEqual(rulers.first?.start ?? 0, era.start, era.id)
                Localization.language = .de
                let german = era.summary
                Localization.language = .en
                XCTAssertNotEqual(german, era.summary, "\(era.id) in both languages")
            }
        }
        let berlin = Set(try TestPackages.chronicle("berlin").eras.map(\.id))
        let braunschweig = Set(try TestPackages.chronicle("braunschweig").eras.map(\.id))
        for id in ["peine", "braunschweiger-land"] {
            let eras = Set(try TestPackages.chronicle(id).eras.map(\.id))
            XCTAssertTrue(eras.isDisjoint(with: berlin.union(braunschweig)), "\(id): era IDs are unique")
        }
    }

    func testAchievements() throws {
        let library = try self.library
        let book = library.achievements
        XCTAssertEqual(book.skipped, [])
        XCTAssertEqual(book.entries.count, 28)
        let remembrance = Set(library.catalog.sights.filter(\.isPlaceOfRemembrance).map(\.id))
        for entry in book.entries {
            XCTAssertTrue(entry.achievement.id.hasPrefix("pe-"), entry.achievement.id)
            XCTAssertTrue(remembrance.isDisjoint(with: entry.members), entry.achievement.id)
            XCTAssertNotNil(entry.achievement.descriptions.text(in: "de"), entry.achievement.id)
        }
        let duttenstedt = Set(library.catalog.sights.filter { $0.district == "Duttenstedt" && !$0.isPlaceOfRemembrance }.map(\.id))
        XCTAssertEqual(duttenstedt.count, 14)
        XCTAssertEqual(Set(try XCTUnwrap(book["pe-district-duttenstedt"]).members), duttenstedt)
        XCTAssertEqual(Set(try XCTUnwrap(book["pe-duttenstedt-history"]).members),
                       ["gedenkstein-1000-jahre-duttenstedt", "burg-duttenstedt", "johanniskirche-duttenstedt", "pfarrhaus-duttenstedt"])
        XCTAssertEqual(book["pe-duttenstedt-life"]?.members.count, 7)
        XCTAssertTrue(Set(try XCTUnwrap(book["pe-duttenstedt-life"]).members).isSubset(of: duttenstedt))
        XCTAssertEqual(book["pe-brunswick-side"]?.members.count, 5)
        XCTAssertEqual(book["pe-all-sights"]?.target, 49)
        XCTAssertEqual(Set(try XCTUnwrap(book["pe-architect-van-norden"]).members),
                       ["weinhandlung-euling", "brauerei-haerke", "geschaeftshaus-fels"])
        XCTAssertEqual(book["pe-churches"]?.members.count, 17)
        XCTAssertTrue(Set(try XCTUnwrap(book["pe-era-hanover"]).members).isSuperset(of: ["gut-rosenthal", "kapelle-roehrse"]))
        XCTAssertFalse(book["pe-era-empire"]?.members.contains("johanniskirche-duttenstedt") ?? true,
                       "Duttenstedt was Brunswick: its church is in no Prussian era")
    }

    /// Duttenstedt's playgrounds, wood, bakery, fire station, kindergarten, meeting place and wall art: categories
    /// the package declares, under core ones – shown with those, and counted by their achievements.
    func testDeclaredCategories() throws {
        let library = try self.library
        XCTAssertEqual(library.issues, [], "every category is known")
        let categories = library.categories
        XCTAssertEqual(categories.core(of: "playground"), .landmark)
        XCTAssertEqual(categories.core(of: "wood"), .park)
        XCTAssertEqual(categories.core(of: "bakery"), .market)
        XCTAssertEqual(categories.core(of: "meeting-place"), .culture)
        XCTAssertEqual(categories.core(of: "mural"), .culture)
        for id in ["playground", "wood", "bakery", "fire-station", "kindergarten", "meeting-place", "mural"] {
            let definition = try XCTUnwrap(categories.definitions[SightCategory(rawValue: id)], id)
            XCTAssertNotNil(definition.title.text(in: "de"), id)
            XCTAssertNotNil(definition.symbol, id)
        }
        let book = library.achievements
        XCTAssertEqual(Set(try XCTUnwrap(book["pe-playgrounds"]).members), ["spielplatz-am-berge", "spielplatz-twieholzkamp"])
        XCTAssertTrue(book["pe-green"]?.members.contains("twieholz") ?? false, "a wood is green")
        XCTAssertFalse(book["pe-churches"]?.members.contains("bad-butterberg") ?? true)
    }

    func testRemembranceGuide() throws {
        let library = try self.library
        let guide = library.remembrance(.en)
        let german = library.remembrance(.de)
        let places = guide.chapters.flatMap(\.places).map(\.sight)
        XCTAssertEqual(places.sorted(), library.catalog.sights.filter(\.isPlaceOfRemembrance).map(\.id).sorted(),
                       "every place of remembrance in exactly one chapter")
        XCTAssertEqual(german.chapters.map { $0.places.map(\.sight) }, guide.chapters.map { $0.places.map(\.sight) })
        for (de, en) in zip(german.chapters, guide.chapters) {
            XCTAssertNotEqual(de.text, en.text, de.id)
            XCTAssertTrue(de.id.hasPrefix("pe-"))
        }
        let walk = try XCTUnwrap(guide.tours.first)
        let length = RemembranceGuide.length(of: walk.stops.compactMap { library.catalog[$0]?.coordinate })
        XCTAssertEqual(length, 3_300, accuracy: 700)
    }

    func testDuttenstedtStandsAlone() throws {
        let file = TestPackages.directory.appendingPathComponent("parts/mapquest.peine.duttenstedt.sights.json")
        let library = SightLibrary(packages: try SightPackageFile.decode(Data(contentsOf: file)))
        XCTAssertEqual(library.issues, [])
        XCTAssertEqual(library.catalog.count, 15)
        XCTAssertEqual(library.achievements["pe-district-duttenstedt"]?.members.count, 14)
        XCTAssertEqual(library.achievements["pe-playgrounds"]?.members.count, 2, "with its own categories")
        XCTAssertEqual(library.histories(.en)["johanniskirche-duttenstedt"]?.context?.ruler?.name, "Albert of Prussia",
                       "with its chronicle")
        XCTAssertEqual(library.regions.map(\.id), ["peine"])
        // With Peine's churches: the church is described twice, and is one sight.
        let churches = try SightPackageFile.decode(Data(contentsOf: TestPackages.directory.appendingPathComponent("parts/mapquest.peine.churches.sights.json")))
        let both = SightLibrary(packages: try SightPackageFile.decode(Data(contentsOf: file)) + churches)
        XCTAssertEqual(both.catalog.count, 15 + 17 - 1)
        XCTAssertEqual(Set(both.packagesOfSight["johanniskirche-duttenstedt"] ?? []), ["mapquest.peine.duttenstedt", "mapquest.peine.churches"])
    }
}
