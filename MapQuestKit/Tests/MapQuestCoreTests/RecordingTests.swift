import XCTest
@testable import MapQuestCore

final class RecordingTests: XCTestCase {
    private var directory: URL!
    private let base = Date(timeIntervalSince1970: 1_780_000_000)  // 2026-05-28

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("recording-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// One fix per second from `start` for `seconds`, walking east at 1.2 m/s from `latitude`, `longitude`.
    private func walk(from start: TimeInterval, seconds: Int, latitude: Double = 52.52, longitude: Double = 13.40) -> [TrackPoint] {
        let metersPerDegree = 111_320 * cos(latitude * .pi / 180)
        return (0..<seconds).map { i in
            TrackPoint(timestamp: base.addingTimeInterval(start + Double(i)), latitude: latitude,
                       longitude: longitude + Double(i) * 1.2 / metersPerDegree, altitude: 40,
                       horizontalAccuracy: 5, verticalAccuracy: 3)
        }
    }

    // MARK: Recovery

    func testTheTrackIsCutAtLongPausesAndJumps() {
        let second: TimeInterval = 2_100        // after a pause of 25 min: a new one
        let third: TimeInterval = 2_640         // 4 min after it, 1 km north: a new one
        let fourth: TimeInterval = 3_000        // 1 min after it, close by: the same
        var points = walk(from: 0, seconds: 600)
        points += walk(from: second, seconds: 300)
        points += walk(from: third, seconds: 300, latitude: 52.53)
        points += walk(from: fourth, seconds: 200, latitude: 52.53, longitude: 13.4045)
        points += walk(from: 10_000, seconds: 60)  // one minute: too short
        let recordings = RecordingRecovery.recordings(in: points)
        XCTAssertEqual(recordings.count, 3)
        XCTAssertEqual(recordings.map(\.fixes), [600, 300, 500])
        // Half a track step wider than the track's times (0.1 s), which the positions' exact times may pass.
        XCTAssertEqual(recordings[0].start, base.addingTimeInterval(-RecordingRecovery.timeMargin))
        XCTAssertEqual(recordings[0].end.timeIntervalSince(base), 599 + RecordingRecovery.timeMargin, accuracy: 0.001)
        XCTAssertEqual(recordings[0].walkedMeters, 599 * 1.2, accuracy: 25)
        XCTAssertTrue(recordings.allSatisfy(\.isRecovered))
        XCTAssertEqual(recordings[2].bounds?.minLatitude ?? 0, 52.53, accuracy: 1e-6)
        // Deterministic IDs: recovering again finds the same recordings.
        XCTAssertEqual(RecordingRecovery.recordings(in: points).map(\.id), recordings.map(\.id))
        XCTAssertEqual(Set(recordings.map(\.id)).count, 3)
    }

    func testRecoveryLeavesOutRecordingsKeptAndReadsTheStore() async throws {
        let points = walk(from: 0, seconds: 1_800)
        let store = InMemoryDataStore()
        try await store.putTrackSegments(stride(from: 0, to: points.count, by: 600).map {
            TrackSegment(points: Array(points[$0..<min($0 + 600, points.count)]))
        })
        // A recording kept from minute 10 to 20 cuts the half hour in two.
        let kept = DateInterval(start: base.addingTimeInterval(600), end: base.addingTimeInterval(1_200))
        let recovered = try await RecordingRecovery.recover(from: store, excluding: [kept])
        XCTAssertEqual(recovered.count, 2)
        XCTAssertEqual(recovered[0].end.timeIntervalSince(base), 599.9, accuracy: 1)
        XCTAssertEqual(recovered[1].start.timeIntervalSince(base), 1_201, accuracy: 1)
        XCTAssertEqual(recovered, RecordingRecovery.recordings(in: points, excluding: [kept]))

        var log = RecordingLog(recordings: [Recording(start: kept.start, end: kept.end)])
        XCTAssertEqual(log.merge(recovered: recovered), 2)
        XCTAssertEqual(log.merge(recovered: recovered), 0, "recovering twice adds nothing")
        XCTAssertEqual(log.recordings.map(\.start), [recovered[0].start, kept.start, recovered[1].start])
        // Overlapping recordings are not added.
        XCTAssertEqual(log.merge(recovered: RecordingRecovery.recordings(in: points)), 0)
    }

    // MARK: What happened

    func testEventsComeFromTheCaptureLogByTime() {
        let start = base, end = base.addingTimeInterval(3_600)
        var log = CaptureLog()
        log.nearby["museum"] = base.addingTimeInterval(60)
        log.nearby["old"] = base.addingTimeInterval(-60)
        log.records["dom"] = CaptureRecord(sightID: "dom", capturedAt: base.addingTimeInterval(120), recordedAt: base.addingTimeInterval(130), celebrated: true)
        // Reached now, where the new area joined area of an hour ago: its area's date is
        // early, but the app noticed it during the recording.
        log.records["tor"] = CaptureRecord(sightID: "tor", capturedAt: base.addingTimeInterval(-3_600), recordedAt: base.addingTimeInterval(200), celebrated: true)
        // Found when the area was worked out again later (e.g. after an import): its area's date.
        log.records["kolk"] = CaptureRecord(sightID: "kolk", capturedAt: base.addingTimeInterval(500), recordedAt: base.addingTimeInterval(90_000), celebrated: true)
        log.addPhoto(TakenPhoto(sightID: "dom", takenAt: base.addingTimeInterval(300), fileName: "dom-1.jpg"))
        log.addPhoto(TakenPhoto(sightID: "dom", takenAt: base.addingTimeInterval(320), fileName: "dom-2.jpg"))
        log.addPhoto(TakenPhoto(sightID: "tor", takenAt: base.addingTimeInterval(7_200), fileName: "tor-1.jpg"))
        log.stations["alex-u"] = CaptureRecord(sightID: "alex-u", capturedAt: base.addingTimeInterval(900), recordedAt: base.addingTimeInterval(900), celebrated: true)
        let achievements = ["cathedrals": base.addingTimeInterval(300), "later": base.addingTimeInterval(9_000)]

        var recording = Recording(start: start, end: end)
        XCTAssertTrue(recording.attribute(log, achievements: achievements))
        XCTAssertEqual(recording.events.map(\.kind), [.nearby, .discovered, .discovered, .captured, .photo, .achievement, .photo, .discovered, .station])
        XCTAssertEqual(recording.events(.photo).compactMap(\.fileName), ["dom-1.jpg", "dom-2.jpg"])
        XCTAssertEqual(recording.events(.discovered).map(\.id), ["dom", "tor", "kolk"], "discoveries count when they were noticed")
        XCTAssertEqual(recording.events(.discovered).map { $0.date.timeIntervalSince(base) }, [130, 200, 500])
        XCTAssertEqual(recording.events(.achievement).map(\.id), ["cathedrals"])
        XCTAssertFalse(recording.attribute(log, achievements: achievements), "nothing twice")

        // What happened is what the log says: a photo deleted later goes with it, the capture stays.
        log.removePhoto(TakenPhoto(sightID: "dom", takenAt: base.addingTimeInterval(320), fileName: "dom-2.jpg"))
        XCTAssertTrue(recording.attribute(log, achievements: achievements))
        XCTAssertEqual(recording.events(.photo).compactMap(\.fileName), ["dom-1.jpg"])
        XCTAssertEqual(recording.events(.captured).map(\.id), ["dom"])
        // Times as files keep them (milliseconds) are the same times.
        var stored = try! RecordingLog.decode(RecordingLog(recordings: [recording]).encoded()).recordings[0]
        XCTAssertFalse(stored.attribute(log, achievements: achievements))
    }

    /// Where new area joins older area, the area's date is the older one's: what the
    /// app noticed while a recording ran belongs to it, not to the older recording.
    func testWhatWasNoticedDuringARecordingIsNotDatedByOlderArea() throws {
        let older = Recording(start: base.addingTimeInterval(-86_400), end: base.addingTimeInterval(-82_800))
        let now = Recording(start: base, end: base.addingTimeInterval(3_600))
        var log = CaptureLog()
        let earlier = base.addingTimeInterval(-86_000)
        log.records["tor"] = CaptureRecord(sightID: "tor", capturedAt: earlier, recordedAt: base.addingTimeInterval(600), celebrated: false)
        log.nearby["dom"] = earlier
        log.nearbyNoticed["dom"] = base.addingTimeInterval(700)
        log.nearby["kolk"] = earlier  // from before the app noted when: its area's date
        log.stations["u-alex"] = CaptureRecord(sightID: "u-alex", capturedAt: earlier, recordedAt: base.addingTimeInterval(800), celebrated: true)

        // The older recording had them by the area's date (as before this was known).
        var wrong = older
        wrong.events = [RecordingEvent(kind: .discovered, id: "tor", date: earlier)]
        var recordings = RecordingLog(recordings: [wrong, now])
        XCTAssertTrue(recordings.attribute(log))
        XCTAssertEqual(recordings[older.id]?.events.map(\.id), ["kolk"], "only what its area dates")
        let events = try XCTUnwrap(recordings[now.id]?.events)
        XCTAssertEqual(events.map(\.kind), [.discovered, .nearby, .station])
        XCTAssertEqual(events.map { $0.date.timeIntervalSince(base) }, [600, 700, 800])

        // While the recording is under way (not kept yet), it counts already.
        var kept = RecordingLog(recordings: [older])
        kept.attribute(log, running: DateInterval(start: base, end: base.addingTimeInterval(1_000)))
        XCTAssertEqual(kept[older.id]?.events.map(\.id), ["kolk"])
        // A recording on its own, with the others' times.
        var single = now
        single.attribute(log, others: [older.interval])
        XCTAssertEqual(single.events.map(\.id), ["tor", "dom", "u-alex"])

        // Achievements count stations from when they were noticed, sights from their first photo.
        log.addPhoto(TakenPhoto(sightID: "tor", takenAt: base.addingTimeInterval(650), fileName: "tor.jpg"))
        let dates = Recording.captureDates(log, recordings: [older.interval, now.interval])
        XCTAssertEqual(dates["u-alex"], base.addingTimeInterval(800))
        XCTAssertEqual(dates["tor"], base.addingTimeInterval(650))
        XCTAssertEqual(Recording.captureDates(log, recordings: [])["u-alex"], earlier, "noticed outside recordings: the area's date")
    }

    /// Dated by the positions (`VisitDating`), visits count when they happened, whenever
    /// the app noticed them; the log's whole seconds still find their recording.
    func testExactDatesCountAsTheyAre() {
        let older = Recording(start: base.addingTimeInterval(-7_200), end: base.addingTimeInterval(-3_600))
        let now = Recording(start: base.addingTimeInterval(0.4), end: base.addingTimeInterval(3_600))
        var log = CaptureLog()
        // Reached in the older recording, noticed only in this one (the app was not running meanwhile).
        log.records["tor"] = CaptureRecord(sightID: "tor", capturedAt: base.addingTimeInterval(-5_000),
                                           recordedAt: base.addingTimeInterval(100), celebrated: true, exact: true)
        // Reached between the two: in neither.
        log.stations["u-alex"] = CaptureRecord(sightID: "u-alex", capturedAt: base.addingTimeInterval(-1_000),
                                               recordedAt: base.addingTimeInterval(100), celebrated: true, exact: true)
        // No position fits: when it was noticed, as before.
        log.records["dom"] = CaptureRecord(sightID: "dom", capturedAt: base.addingTimeInterval(-90_000),
                                           recordedAt: base.addingTimeInterval(200), celebrated: true, exact: false)
        // Came near at the recording's first position (it began at 12:00:00.4, the position
        // at 12:00:00.7 is kept as 12:00:00 – before it began).
        log.nearby["kolk"] = base
        log.nearbyExact["kolk"] = true
        var recordings = RecordingLog(recordings: [older, now])
        XCTAssertTrue(recordings.attribute(log))
        XCTAssertEqual(recordings[older.id]?.events.map(\.id), ["tor"])
        XCTAssertEqual(recordings[now.id]?.events.map(\.id), ["kolk", "dom"])
        XCTAssertEqual(Recording.captureDates(log, recordings: recordings.intervals)["u-alex"], base.addingTimeInterval(-1_000))
        XCTAssertEqual(Recording.index(of: base.addingTimeInterval(-1), in: [now.interval]), nil, "a whole second before: not")
        // Decided on the second the log keeps, so that it stays where it is once saved.
        let late = DateInterval(start: base.addingTimeInterval(0.2), duration: 60)
        XCTAssertNil(Recording.index(of: base.addingTimeInterval(-0.4), in: [late]))
        XCTAssertNil(Recording.index(of: base.addingTimeInterval(-1), in: [late]))
        XCTAssertEqual(Recording.index(of: base.addingTimeInterval(0.1), in: [late]), 0)
        XCTAssertEqual(Recording.index(of: base, in: [late]), 0)
    }

    func testNearbySightsKeepWhenTheyWereNoticed() {
        let sight = Sight(id: "s", name: "S", category: .monument, latitude: 52.52, longitude: 13.40, radius: 40)
        let area = snapshot([piece(around: sight.coordinate, half: 10, discovered: base)])
        var log = CaptureLog()
        let noticed = base.addingTimeInterval(86_400)
        XCTAssertEqual(SightCapture.updateNearby(&log, sights: [sight], snapshots: [area], tolerance: 300, now: noticed), ["s"])
        XCTAssertEqual(log.nearby["s"], base)
        XCTAssertEqual(log.nearbyNoticed["s"], noticed)
        let decoded = try? JSONDecoder().decode(CaptureLog.self, from: JSONEncoder().encode(log))
        XCTAssertEqual(decoded?.nearbyNoticed["s"], noticed)
        // Logs from before have none.
        XCTAssertEqual(try? JSONDecoder().decode(CaptureLog.self, from: Data(#"{"version": 2, "records": {}}"#.utf8)).nearbyNoticed, [:])
    }

    func testRecordingsAreKeptAsJSONAndSurviveUnknownEvents() throws {
        var recording = Recording(start: base, end: base.addingTimeInterval(900), fixes: 900, walkedMeters: 1_050,
                                  bounds: GeoBoundingBox(minLatitude: 52.5, minLongitude: 13.4, maxLatitude: 52.51, maxLongitude: 13.42),
                                  uncovered: ["circle-50m": 12_345.5])
        recording.events = [RecordingEvent(kind: .photo, id: "dom", date: base.addingTimeInterval(10), fileName: "dom-1.jpg")]
        let log = RecordingLog(recordings: [recording], hasRecovered: true)
        let store = FileRecordingStore(directory: directory, sourceID: "local/me")
        XCTAssertEqual(store.url.lastPathComponent, "local_me.json")
        XCTAssertEqual(try store.load(), RecordingLog(), "no file yet")
        try store.save(log)
        XCTAssertEqual(try store.load(), log)

        // A newer app's event kind, and a damaged recording, are skipped – not the file.
        var text = String(decoding: try log.encoded(pretty: true), as: UTF8.self)
        text = text.replacingOccurrences(of: "\"kind\" : \"photo\"", with: "\"kind\" : \"teleported\"")
        text = text.replacingOccurrences(of: "\"recordings\" : [", with: "\"recordings\" : [\n{\"id\": \"broken\"},")
        let decoded = try RecordingLog.decode(Data(text.utf8))
        XCTAssertEqual(decoded.recordings.count, 1)
        XCTAssertEqual(decoded.recordings[0].events, [])
        XCTAssertEqual(decoded.recordings[0].uncovered, ["circle-50m": 12_345.5])
        XCTAssertTrue(decoded.hasRecovered)
        try store.delete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
    }

    func testTheLogStaysInOrder() {
        let a = Recording(start: base, end: base.addingTimeInterval(60))
        let b = Recording(start: base.addingTimeInterval(1_000), end: base.addingTimeInterval(1_060))
        var log = RecordingLog(recordings: [b, a])
        XCTAssertEqual(log.recordings.map(\.id), [a.id, b.id])
        log.update(a.id) { $0.start = base.addingTimeInterval(2_000) }
        XCTAssertEqual(log.recordings.map(\.id), [b.id, a.id])
        XCTAssertEqual(log[a.id]?.start, base.addingTimeInterval(2_000))
        log.remove(b.id)
        XCTAssertEqual(log.recordings.map(\.id), [a.id])
    }

    func testTwoRecordingsJoinAsIfRecordedInOne() {
        // Stopped after 20 minutes, started again 10 minutes later, 15 more minutes.
        let firstWalk = walk(from: 0, seconds: 1_200)
        let secondWalk = walk(from: 1_800, seconds: 900, latitude: 52.53)
        var first = Recording(start: base, end: base.addingTimeInterval(1_200),
                              uncovered: ["circle-50m": 100, "view-1": 40], measured: ["circle-50m"],
                              events: [RecordingEvent(kind: .discovered, id: "a", date: base.addingTimeInterval(600))])
        first.measure(firstWalk)
        var second = Recording(start: base.addingTimeInterval(1_800), end: base.addingTimeInterval(2_700),
                               uncovered: ["circle-50m": 30],
                               events: [RecordingEvent(kind: .nearby, id: "b", date: base.addingTimeInterval(1_900))])
        second.measure(secondWalk)
        let later = Recording(start: base.addingTimeInterval(9_000), end: base.addingTimeInterval(9_600))
        var log = RecordingLog(recordings: [later, second, first])

        XCTAssertNil(log.join(first.id, UUID()))
        XCTAssertNil(log.join(first.id, first.id))
        XCTAssertEqual(log.recordings.count, 3)
        let joined = try! XCTUnwrap(log.join(second.id, first.id))
        XCTAssertEqual(log.recordings.map(\.id), [joined.id, later.id])
        XCTAssertFalse([first.id, second.id].contains(joined.id))
        XCTAssertEqual(joined.interval, DateInterval(start: base, end: base.addingTimeInterval(2_700)))
        XCTAssertFalse(joined.isRecovered)

        // The figures of the whole track: the pause walks nothing.
        var whole = Recording(start: base, end: base.addingTimeInterval(2_700))
        whole.measure(firstWalk + secondWalk)
        XCTAssertEqual(joined.fixes, whole.fixes)
        XCTAssertEqual(joined.walkedMeters, whole.walkedMeters, accuracy: 0.001)
        XCTAssertGreaterThan(joined.walkedMeters, 2_000)
        XCTAssertEqual(joined.bounds, whole.bounds)

        // The areas add up until worked out anew; the events of both, in order.
        XCTAssertEqual(joined.uncovered, ["circle-50m": 130, "view-1": 40])
        XCTAssertTrue(joined.measured.isEmpty)
        XCTAssertEqual(joined.events.map(\.id), ["a", "b"])
    }

    // MARK: New area

    private func sample(_ latitude: Double, _ longitude: Double, at seconds: TimeInterval) -> LocationSample {
        LocationSample(latitude: latitude, longitude: longitude, altitude: 40, horizontalAccuracy: 5, timestamp: base.addingTimeInterval(seconds))
    }

    func testTheNewAreaIsWhatTheRecordingAddedNearby() async throws {
        let model = CircleDiscoveryModel(radius: 50)
        let metersPerDegree = 111_320 * cos(52.52 * .pi / 180)
        let store = InMemoryDataStore()
        // Before: a position at P, and one far away (not read, no effect). During: 50 m east of P.
        try await store.addSamples([
            sample(52.52, 13.40, at: -3_600),
            sample(52.60, 13.60, at: -1_800),
            sample(52.52, 13.40 + 50 / metersPerDegree, at: 100),
        ])
        let recording = Recording(start: base, end: base.addingTimeInterval(600))
        let discovery = RecordingDiscovery(store: store)
        let area = try await discovery.newArea(of: recording, model: model)
        // A circle without its lens with the circle before (two 50 m circles 50 m apart).
        let circle = Double.pi * 50 * 50
        let lens = 2 * 50 * 50 * acos(0.5) - 25 * (4 * 50 * 50 - 50 * 50).squareRoot()
        XCTAssertEqual(area.totalAreaSquareMeters, circle - lens, accuracy: (circle - lens) * 0.02)
        XCTAssertEqual(area.layer, model.layer)
        // The new area lies east of P only.
        XCTAssertFalse(area.isDiscovered(WebMercator.project(GeoCoordinate(latitude: 52.52, longitude: 13.40))))
        XCTAssertTrue(area.isDiscovered(WebMercator.project(GeoCoordinate(latitude: 52.52, longitude: 13.40 + 80 / metersPerDegree))))

        // Cached in the store, and read back from there.
        let layer = discovery.cacheLayer(of: recording.id, model: model)
        let layers = try await store.layers()
        XCTAssertTrue(layers.contains(layer))
        let again = try await discovery.newArea(of: recording, model: model)
        XCTAssertEqual(again.totalAreaSquareMeters, area.totalAreaSquareMeters, accuracy: 0.01)
        try await discovery.deleteCaches(keeping: [])
        let remaining = try await store.layers()
        XCTAssertFalse(remaining.contains(layer))

        // Nothing new: a recording where everything was known.
        let known = Recording(start: base.addingTimeInterval(-3_595), end: base.addingTimeInterval(-3_500))
        try await store.addSamples([sample(52.52, 13.40, at: -3_590)])
        let none = try await discovery.newArea(of: known, model: model)
        XCTAssertEqual(none.totalAreaSquareMeters, 0)
        // A recording without positions kept.
        let empty = try await discovery.newArea(of: Recording(start: base.addingTimeInterval(5_000), end: base.addingTimeInterval(6_000)), model: model)
        XCTAssertTrue(empty.piecesByTile.isEmpty)
    }

    func testAreasSeenBeforeLeaveNoSlivers() async throws {
        // Walking back along a street: the way back reveals nothing, though the
        // engine simplifies the edge anew.
        let model = CircleDiscoveryModel(radius: 50)
        let metersPerDegree = 111_320 * cos(52.52 * .pi / 180)
        let before = (0..<20).map { sample(52.52, 13.40 + Double($0) * 20 / metersPerDegree, at: -1_000 + Double($0) * 15) }
        let back = (0..<20).map { sample(52.52, 13.40 + Double(19 - $0) * 20 / metersPerDegree, at: Double($0) * 15) }
        let (none, _) = try await RecordingDiscovery.newArea(during: back, before: before, model: model)
        XCTAssertLessThan(none.totalAreaSquareMeters, 1, "no slivers")

        // A little further north (1.1 m): a thin strip along the north edge, 480 m long, is new.
        let shifted = (0..<20).map { sample(52.52 + 0.000_01, 13.40 + Double(19 - $0) * 20 / metersPerDegree, at: Double($0) * 15) }
        let (strip, _) = try await RecordingDiscovery.newArea(during: shifted, before: before, model: model)
        XCTAssertEqual(strip.totalAreaSquareMeters, 480 * 1.113, accuracy: 480 * 1.113 * 0.15)
    }

    /// A recording's times may be less precise than its positions' (track steps of
    /// 0.1 s; whole seconds in files from before milliseconds were kept): positions
    /// at its very ends are still its own.
    func testPositionsAtTheEndsBelongToTheRecording() async throws {
        let model = CircleDiscoveryModel(radius: 50)
        let metersPerDegree = 111_320 * cos(52.52 * .pi / 180)
        let store = InMemoryDataStore()
        // Two circles 150 m apart, the first fix 0.07 s after the start of the walk, the last 0.6 s before its end.
        try await store.addSamples([sample(52.52, 13.40, at: 0.07), sample(52.52, 13.40 + 150 / metersPerDegree, at: 299.4)])
        let track = [TrackPoint(timestamp: base.addingTimeInterval(0.07), latitude: 52.52, longitude: 13.40, altitude: 40, horizontalAccuracy: 5, verticalAccuracy: 3)]
            + walk(from: 1, seconds: 299)
        let recovered = try XCTUnwrap(RecordingRecovery.recordings(in: track).first)
        XCTAssertLessThanOrEqual(recovered.start, base.addingTimeInterval(0.07), "its track time was rounded up to 0.1 s")
        // As kept in a file from before milliseconds were (whole seconds: 0 to 299).
        let truncated = Recording(id: recovered.id, start: base, end: base.addingTimeInterval(299), isRecovered: true)
        let circle = Double.pi * 50 * 50
        for recording in [recovered, truncated] {
            let area = try await RecordingDiscovery(store: store).newArea(of: recording, model: model, caches: false)
            XCTAssertEqual(area.totalAreaSquareMeters, 2 * circle, accuracy: 2 * circle * 0.02)
        }

        // Kept to the millisecond now; files with whole seconds still read.
        let precise = Recording(start: base.addingTimeInterval(0.07), end: base.addingTimeInterval(299.95))
        let read = try RecordingLog.decode(RecordingLog(recordings: [precise]).encoded()).recordings[0]
        XCTAssertEqual(read.start.timeIntervalSince(base), 0.07, accuracy: 0.001)
        XCTAssertEqual(read.end.timeIntervalSince(base), 299.95, accuracy: 0.001)
        let old = #"{"version": 1, "hasRecovered": true, "recordings": [{"id": "\#(precise.id)", "start": "2026-05-28T20:26:40Z", "end": "2026-05-28T20:31:39Z"}]}"#
        XCTAssertEqual(try RecordingLog.decode(Data(old.utf8)).recordings.first?.start, base)
    }

    func testAMeasuredFigureIsKnownAndADamagedFileIsKeptAside() throws {
        var recording = Recording(start: base, end: base.addingTimeInterval(600), uncovered: ["circle-50m": 1_000, "viewshed": 5_000])
        recording.measured = ["circle-50m"]
        let read = try RecordingLog.decode(RecordingLog(recordings: [recording]).encoded()).recordings[0]
        XCTAssertEqual(read.measured, ["circle-50m"])
        XCTAssertEqual(try RecordingLog.decode(Data(#"{"recordings": [{"id": "\#(UUID())", "start": "2026-05-28T20:26:40Z", "end": "2026-05-28T20:31:39Z", "uncovered": {"circle-50m": 3}}]}"#.utf8)).recordings[0].measured, [],
                       "figures from before were the growth of the whole area")

        let store = FileRecordingStore(directory: directory, sourceID: "me")
        try Data("{ not json".utf8).write(to: store.url)
        XCTAssertThrowsError(try store.load()) { XCTAssertTrue($0 is DecodingError) }
        let aside = try store.moveAside(now: base)
        XCTAssertEqual(aside.lastPathComponent, "me.damaged-1780000000.json")
        XCTAssertEqual(try Data(contentsOf: aside), Data("{ not json".utf8))
        XCTAssertEqual(try store.load(), RecordingLog(), "the next file starts afresh")
    }

    // MARK: Export

    /// The first version with recordings reads their times as whole seconds and drops a
    /// recording that has fractions: the files keep whole seconds holding the recording, the
    /// milliseconds beside them; files in between (milliseconds in `start`, `end`) still read.
    func testRecordingFilesStayReadableByTheFirstVersion() throws {
        let start = base.addingTimeInterval(0.25), end = base.addingTimeInterval(600.5)
        var recording = Recording(start: start, end: end, isRecovered: true)
        recording.events = [RecordingEvent(kind: .discovered, id: "dom", date: base.addingTimeInterval(30.7))]
        let data = try RecordingLog(recordings: [recording], hasRecovered: true).encoded()
        // As that version decodes (strict ISO 8601).
        struct First: Decodable {
            struct Event: Decodable { var kind: String; var id: String; var date: Date }
            struct Entry: Decodable { var id: UUID; var start: Date; var end: Date; var events: [Event] }
            var recordings: [Entry]
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let first = try decoder.decode(First.self, from: data)
        XCTAssertEqual(first.recordings.first?.start, base, "the second it began in")
        XCTAssertEqual(first.recordings.first?.end, base.addingTimeInterval(601), "the second after it ended")
        XCTAssertEqual(first.recordings.first?.events.first?.date, base.addingTimeInterval(30))
        // This version: to the millisecond.
        let read = try RecordingLog.decode(data).recordings[0]
        XCTAssertEqual(read.start.timeIntervalSince(start), 0, accuracy: 0.001)
        XCTAssertEqual(read.end.timeIntervalSince(end), 0, accuracy: 0.001)
        // A file in between.
        let between = #"{"version":1,"hasRecovered":true,"recordings":[{"id":"\#(recording.id.uuidString)","start":"2026-05-28T20:26:40.250Z","end":"2026-05-28T20:36:40.500Z","events":[]}]}"#
        let old = try RecordingLog.decode(Data(between.utf8)).recordings[0]
        XCTAssertEqual(old.start.timeIntervalSince(start), 0, accuracy: 0.001)
        XCTAssertEqual(old.end.timeIntervalSince(end), 0, accuracy: 0.001)
    }

    func testExportsCarryRecordingsAndOlderOnesRecoverThem() async throws {
        let points = walk(from: 0, seconds: 900) + walk(from: 3_600, seconds: 900)
        let store = InMemoryDataStore()
        try await store.putTrackSegments([TrackSegment(points: points)])
        var log = CaptureLog()
        log.records["dom"] = CaptureRecord(sightID: "dom", capturedAt: base.addingTimeInterval(3_700), recordedAt: base.addingTimeInterval(3_700), celebrated: true)
        var recordings = RecordingLog(recordings: RecordingRecovery.recordings(in: points))
        recordings.attribute(log)
        recordings.update(recordings.recordings[0].id) { $0.uncovered = ["circle-50m": 4_200] }

        let url = directory.appendingPathComponent("v2.zip")
        let manifest = try DataArchive.write(DataArchive.Export(
            source: .init(id: "me", name: "Me"), samples: [], track: points, captureLog: log, recordings: recordings
        ), to: url)
        XCTAssertEqual(manifest.version, 2)
        XCTAssertEqual(manifest.recordings, 2)
        let reader = try DataArchive.Reader(url: url)
        // Times to the millisecond: as written, read back the same.
        XCTAssertEqual(try reader.recordings()?.encoded(), try recordings.encoded())
        let restored = InMemoryDataStore()
        try await DataArchive.restorePositions(from: reader, into: restored)
        let fromV2 = try await DataArchive.restoreRecordings(from: reader, store: restored, captureLog: log)
        XCTAssertEqual(try fromV2.encoded(), try recordings.encoded())
        for (read, written) in zip(fromV2.recordings, recordings.recordings) {
            XCTAssertEqual(read.start.timeIntervalSince(written.start), 0, accuracy: 0.001)
        }

        // The same export as version 1 wrote it: no recordings file, no count.
        let v1 = directory.appendingPathComponent("v1.zip")
        let zip = try ZipReader(url: url)
        let writer = try ZipWriter(url: v1)
        for entry in zip.entries where entry.path != "recordings/recordings.json" {
            var data = try zip.data(entry)
            if entry.path == "manifest.json" {
                var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                json["version"] = 1
                json["recordings"] = nil
                data = try JSONSerialization.data(withJSONObject: json)
            }
            try writer.add(entry.path, data: data)
        }
        try writer.finish()
        let old = try DataArchive.Reader(url: v1)
        XCTAssertEqual(old.manifest.version, 1)
        XCTAssertNil(old.manifest.recordings)
        XCTAssertNil(try old.recordings())
        let into = InMemoryDataStore()
        try await DataArchive.restorePositions(from: old, into: into)
        let recovered = try await DataArchive.restoreRecordings(from: old, store: into, captureLog: try old.captureLog())
        XCTAssertTrue(recovered.hasRecovered)
        XCTAssertEqual(recovered.recordings.map(\.start), recordings.recordings.map(\.start))
        XCTAssertEqual(recovered.recordings[0].measured, [], "worked out again from the positions")
        XCTAssertEqual(recovered.recordings[1].events(.discovered).map(\.id), ["dom"])
    }
}
