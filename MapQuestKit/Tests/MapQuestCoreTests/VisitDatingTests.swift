import XCTest
@testable import MapQuestCore

final class VisitDatingTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_780_000_000)  // 2026-05-28
    private let start = GeoCoordinate(latitude: 52.52, longitude: 13.40)

    /// Positions every `step` metres east of `start`, from `from` to `to` metres, `seconds` apart from `time`.
    private func walk(from: Double, to: Double, step: Double = 20, at time: Date, seconds: TimeInterval = 15) -> [LocationSample] {
        stride(from: from, through: to, by: step).enumerated().map { i, meters in
            LocationSample(coordinate: east(start, meters), altitude: 40, horizontalAccuracy: 5, verticalAccuracy: 5,
                           timestamp: time.addingTimeInterval(Double(i) * seconds))
        }
    }

    /// The real way: a walk, a month later one going on from where it ended to a sight.
    /// Where the new area joins the old in a tile, the merged piece keeps the old date –
    /// the sight's area date is a month too early; the positions date it.
    func testTheFirstPositionInReachDatesTheVisitNotTheMergedArea() async throws {
        let store = InMemoryDataStore()
        let engine = DiscoveryEngine(model: CircleDiscoveryModel(radius: 50), store: store)
        let recorder = LocationRecorder(store: store, engines: [engine])
        // The storage tile (zoom 16, about 370 m wide here) from 222 to 594 m east of `start`
        // holds the end of the first walk and the sight and station: the pieces merge there.
        let earlier = base.addingTimeInterval(-30 * 86_400)
        let first = walk(from: 230, to: 250, at: earlier)
        let second = walk(from: 270, to: 700, at: base)
        for sample in first { _ = try await recorder.record(sample) }
        try await recorder.finishSampling()
        for sample in second { _ = try await recorder.record(sample) }
        try await recorder.finishSampling()

        // Not a position within 5 m of where they would reach them: no doubt which one does.
        let sight = Sight(id: "s", name: "S", category: .monument, latitude: east(start, 575).latitude,
                          longitude: east(start, 575).longitude, radius: 40)
        let station = Station(id: "u", name: "U", system: .ubahn, lines: ["U1"], latitude: east(start, 455).latitude,
                              longitude: east(start, 455).longitude, radius: 80)
        let area = [await engine.snapshot()]
        let noticed = base.addingTimeInterval(3_600)
        var log = CaptureLog()
        SightCapture.update(&log, sights: [sight], snapshots: area, now: noticed)
        StationCapture.update(&log, stations: [station], snapshots: area, now: noticed)
        // Came near: the 300 m are measured on a log without the discovery.
        var near = CaptureLog()
        SightCapture.updateNearby(&near, sights: [sight], snapshots: area, tolerance: SightCapture.nearbyTolerance(circleRadius: 50), now: noticed)
        log.nearby = near.nearby
        log.nearbyNoticed = near.nearbyNoticed
        let areaDate = try XCTUnwrap(log.records["s"]?.capturedAt)
        XCTAssertLessThan(areaDate, base, "the area dates it to the first walk (what this is about)")
        XCTAssertLessThan(try XCTUnwrap(log.stations["u"]?.capturedAt), base)
        XCTAssertLessThan(try XCTUnwrap(log.nearby["s"]), base)

        let requests = VisitDating.requests(in: log, sights: [sight], stations: [station], circleRadius: 50,
                                            nearbyTolerance: SightCapture.nearbyTolerance(circleRadius: 50))
        XCTAssertEqual(Set(requests.map(\.kind)), [.discovered, .nearby, .station])
        let answers = await VisitDating.dates(of: requests, in: store)
        XCTAssertFalse(answers.failed)
        let results = answers.dates
        XCTAssertEqual(results.count, 3)
        XCTAssertTrue(VisitDating.apply(results, to: &log))

        // Expected: the first position of the second walk within reach.
        func firstWithin(_ meters: Double, of place: GeoCoordinate) -> Date? {
            second.first { $0.coordinate.distance(to: place) <= meters }?.timestamp
        }
        let discovered = try XCTUnwrap(firstWithin(50 + sight.captureTolerance, of: sight.coordinate))
        let nearby = try XCTUnwrap(firstWithin(SightCapture.nearbyDistance, of: sight.coordinate))
        let collected = try XCTUnwrap(firstWithin(50 + station.captureTolerance, of: station.coordinate))
        XCTAssertEqual(log.records["s"]?.capturedAt, discovered)
        XCTAssertEqual(log.records["s"]?.exact, true)
        XCTAssertEqual(log.nearby["s"], nearby)
        XCTAssertEqual(log.nearbyExact["s"], true)
        XCTAssertEqual(log.stations["u"]?.capturedAt, collected)
        XCTAssertEqual(log.stations["u"]?.exact, true)
        XCTAssertLessThan(nearby, discovered, "came near before it was discovered")
        XCTAssertGreaterThanOrEqual(nearby, base)
        // Dated once: nothing is asked again.
        XCTAssertTrue(VisitDating.requests(in: log, sights: [sight], stations: [station], circleRadius: 50, nearbyTolerance: 250).isEmpty)
        XCTAssertFalse(VisitDating.apply(results, to: &log))
    }

    private func request(_ kind: VisitDating.Request.Kind, area: Date, noticed: Date?) -> VisitDating.Request {
        VisitDating.Request(kind: kind, id: "s", coordinate: east(start, 500), circleRadius: 50, tolerance: 0, area: area, noticed: noticed)
    }

    /// Only positions between the area's date and when the app noticed count: earlier
    /// ones made other area, later ones came after the visit was known.
    func testOnlyPositionsBetweenTheAreaAndWhenNoticedCount() async throws {
        let store = InMemoryDataStore()
        try await store.addSamples([
            // There before the area's date (then the area would be older): left out.
            LocationSample(coordinate: east(start, 500), altitude: 40, timestamp: base.addingTimeInterval(-10)),
            // Too far.
            LocationSample(coordinate: east(start, 560), altitude: 40, timestamp: base.addingTimeInterval(100)),
            LocationSample(coordinate: east(start, 540), altitude: 40, timestamp: base.addingTimeInterval(200)),
            LocationSample(coordinate: east(start, 500), altitude: 40, timestamp: base.addingTimeInterval(300)),
        ])
        let date = try await VisitDating.date(of: request(.discovered, area: base, noticed: base.addingTimeInterval(1_000)), in: store)
        XCTAssertEqual(date, base.addingTimeInterval(200))
        // The log keeps whole seconds: a position within the second before still counts.
        let cut = try await VisitDating.date(of: request(.discovered, area: base.addingTimeInterval(200.5), noticed: nil), in: store)
        XCTAssertEqual(cut, base.addingTimeInterval(200))
        // Noticed before the position: it cannot be what reached the place.
        let none = try await VisitDating.date(of: request(.discovered, area: base, noticed: base.addingTimeInterval(150)), in: store)
        XCTAssertNil(none)
    }

    /// No position explains the area (a gap closed around the place, positions gone):
    /// the area's date stays, marked, and is not looked at again – a discovery no
    /// earlier than when you came near.
    func testWithoutAPositionTheAreaDateStaysAndIsNotAskedAgain() {
        var log = CaptureLog()
        let noticed = base.addingTimeInterval(5_000)
        log.records["s"] = CaptureRecord(sightID: "s", capturedAt: base, recordedAt: noticed, celebrated: true)
        log.nearby["s"] = base.addingTimeInterval(-100)
        log.records["t"] = CaptureRecord(sightID: "t", capturedAt: base, recordedAt: noticed, celebrated: true)
        let sights = ["s", "t"].map { Sight(id: $0, name: $0, category: .monument, latitude: 52.52, longitude: 13.41, radius: 40) }
        let requests = VisitDating.requests(in: log, sights: sights, stations: [], circleRadius: 50, nearbyTolerance: 250)
        XCTAssertEqual(requests.count, 3)
        // The nearby mark was dated later by a position; "s" and "t" have none.
        let came = base.addingTimeInterval(1_000)
        let results = requests.map { ($0, $0.kind == .nearby ? came : nil) as (VisitDating.Request, Date?) }
        XCTAssertTrue(VisitDating.apply(results, to: &log))
        XCTAssertEqual(log.nearby["s"], came)
        XCTAssertEqual(log.records["s"]?.capturedAt, came, "not discovered before you came near")
        XCTAssertEqual(log.records["s"]?.exact, false)
        XCTAssertEqual(log.records["t"]?.capturedAt, base)
        XCTAssertEqual(log.records["t"]?.exact, false)
        XCTAssertTrue(VisitDating.requests(in: log, sights: sights, stations: [], circleRadius: 50, nearbyTolerance: 250).isEmpty)
    }

    /// What changed meanwhile is left as it is: a discovery forgotten and made again, a
    /// capture from afar (its photo dates it), a sight no package has any more.
    func testOnlyWhatIsStillAskedAboutIsWritten() {
        var log = CaptureLog()
        log.records["s"] = CaptureRecord(sightID: "s", capturedAt: base, recordedAt: base, celebrated: true)
        log.records["afar"] = CaptureRecord(sightID: "afar", capturedAt: base, recordedAt: base, celebrated: true, fromAfar: 120)
        log.records["gone"] = CaptureRecord(sightID: "gone", capturedAt: base, recordedAt: base, celebrated: true)
        let sights = ["s", "afar"].map { Sight(id: $0, name: $0, category: .monument, latitude: 52.52, longitude: 13.41, radius: 40) }
        let requests = VisitDating.requests(in: log, sights: sights, stations: [], circleRadius: 50, nearbyTolerance: 250)
        XCTAssertEqual(requests.map(\.id), ["s"])
        log.records["s"]?.capturedAt = base.addingTimeInterval(60)
        XCTAssertFalse(VisitDating.apply([(requests[0], base.addingTimeInterval(30))], to: &log))
        XCTAssertEqual(log.records["s"]?.capturedAt, base.addingTimeInterval(60))
        XCTAssertNil(log.records["s"]?.exact)
        // A photo from afar is exact as it is.
        var afar = CaptureLog()
        afar.captureFromAfar(TakenPhoto(sightID: "afar", takenAt: base, fileName: "afar.jpg"), distance: 120, now: base)
        XCTAssertEqual(afar.records["afar"]?.exact, true)
    }

    /// A store that cannot answer (e.g. a server out of reach): nothing is written, to be asked again.
    func testWhatTheStoreCannotAnswerIsAskedAgain() async {
        final class Failing: LocationStore, @unchecked Sendable {
            func addSamples(_ samples: [LocationSample]) async throws {}
            func samples(matching query: LocationQuery) async throws -> [LocationSample] { throw URLError(.notConnectedToInternet) }
            func sampleCount() async throws -> Int { 0 }
            func removeAllSamples() async throws {}
        }
        let answers = await VisitDating.dates(of: [request(.discovered, area: base, noticed: nil)], in: Failing())
        XCTAssertTrue(answers.dates.isEmpty)
        XCTAssertTrue(answers.failed)
    }

    /// A position whose circle ends just short of the place did not reach it, however
    /// close: it is tested as the area is, by the circle's polygon.
    func testANearMissIsNotAVisit() async throws {
        let store = InMemoryDataStore()
        let month = base.addingTimeInterval(-30 * 86_400)
        try await store.addSamples([
            LocationSample(coordinate: east(start, 551.5), altitude: 40, timestamp: month),
            LocationSample(coordinate: east(start, 530), altitude: 40, timestamp: base),
        ])
        let date = try await VisitDating.date(of: request(.discovered, area: month, noticed: base.addingTimeInterval(60)), in: store)
        XCTAssertEqual(date, base)
    }

    /// A store without positions around the place (a stand-in, or not imported yet) cannot
    /// tell: nothing is marked. With positions around but none reaching it, none fits.
    func testAStoreWithoutPositionsThereMarksNothing() async throws {
        let empty = InMemoryDataStore()
        let request = request(.discovered, area: base, noticed: base.addingTimeInterval(600))
        var answers = await VisitDating.dates(of: [request], in: empty)
        XCTAssertTrue(answers.dates.isEmpty)
        XCTAssertFalse(answers.failed)
        let around = InMemoryDataStore()
        try await around.addSamples([LocationSample(coordinate: east(start, 300), altitude: 40, timestamp: base.addingTimeInterval(10))])
        answers = await VisitDating.dates(of: [request], in: around)
        XCTAssertEqual(answers.dates.count, 1)
        XCTAssertNil(answers.dates.first?.1)
        // Only positions from before the app noticed show it.
        try await empty.addSamples([LocationSample(coordinate: east(start, 300), altitude: 40, timestamp: base.addingTimeInterval(900))])
        answers = await VisitDating.dates(of: [request], in: empty)
        XCTAssertTrue(answers.dates.isEmpty)
    }

    /// A nearby mark dated after its discovery was (none fitted that) lifts the discovery.
    func testANearbyMarkDatedLaterLiftsTheDiscovery() {
        var log = CaptureLog()
        let noticed = base.addingTimeInterval(5_000)
        log.records["s"] = CaptureRecord(sightID: "s", capturedAt: base.addingTimeInterval(-90_000), recordedAt: noticed,
                                         celebrated: true, exact: false)
        log.nearby["s"] = base.addingTimeInterval(-90_000)
        let near = VisitDating.Request(kind: .nearby, id: "s", coordinate: start, circleRadius: 50, tolerance: 250,
                                       area: base.addingTimeInterval(-90_000), noticed: noticed)
        XCTAssertTrue(VisitDating.apply([(near, base.addingTimeInterval(1_000))], to: &log))
        XCTAssertEqual(log.nearby["s"], base.addingTimeInterval(1_000))
        XCTAssertEqual(log.records["s"]?.capturedAt, base.addingTimeInterval(1_000))
        XCTAssertEqual(log.records["s"]?.exact, false)
    }

    /// After a log that could not be read was set aside, the photos in the folder capture
    /// their sights again – from their first – and nothing twice.
    func testPhotosInTheFolderCaptureTheirSightsAgain() {
        let first = base, later = base.addingTimeInterval(3_600)
        let names = [
            TakenPhoto.fileName(sightID: "brandenburger-tor", takenAt: later),
            TakenPhoto.fileName(sightID: "brandenburger-tor", takenAt: first),
            TakenPhoto.fileName(sightID: "st. marien", takenAt: first),
            TakenPhoto.fileName(sightID: "gone", takenAt: first),
            ".DS_Store", "notes.txt", "x-abc.jpg",
        ]
        XCTAssertEqual(names[0], "brandenburger-tor-1780003600000.jpg")
        var log = CaptureLog()
        XCTAssertEqual(log.recoverPhotos(named: names, sightIDs: ["brandenburger-tor", "st. marien"]), 3)
        XCTAssertEqual(log.photos["brandenburger-tor"]?.capturedAt, first)
        XCTAssertEqual(log.photos["brandenburger-tor"]?.takenAt, later, "showing the latest")
        XCTAssertEqual(log.photos(of: "brandenburger-tor").count, 2)
        XCTAssertTrue(log.isCaptured("st. marien"))
        XCTAssertFalse(log.isCaptured("gone"))
        XCTAssertEqual(log.recoverPhotos(named: names, sightIDs: ["brandenburger-tor", "st. marien"]), 0)
    }

    /// The marks survive the file (and logs from before have none).
    func testTheMarksAreKeptInTheFile() throws {
        var log = CaptureLog()
        log.records["s"] = CaptureRecord(sightID: "s", capturedAt: base, recordedAt: base, celebrated: true, exact: true)
        log.nearby["n"] = base
        log.nearbyExact["n"] = false
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dating-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileCaptureStore(directory: directory, sourceID: "me")
        try store.save(log)
        let loaded = try store.load()
        XCTAssertEqual(loaded.records["s"]?.exact, true)
        XCTAssertEqual(loaded.nearbyExact, ["n": false])
        let old = try JSONDecoder().decode(CaptureLog.self, from: Data(#"{"version": 2, "records": {"s": {"sightID": "s", "capturedAt": 0, "recordedAt": 0, "celebrated": true}}}"#.utf8))
        XCTAssertNil(old.records["s"]?.exact)
        XCTAssertEqual(old.nearbyExact, [:])

        // A log that cannot be decoded is moved aside, not written over.
        try Data("{".utf8).write(to: store.url)
        XCTAssertThrowsError(try store.load()) { XCTAssertTrue($0 is DecodingError) }
        let aside = try store.moveAside(now: base)
        XCTAssertEqual(aside.lastPathComponent, "me.damaged-1780000000.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
        XCTAssertEqual(try Data(contentsOf: aside), Data("{".utf8))
    }
}
