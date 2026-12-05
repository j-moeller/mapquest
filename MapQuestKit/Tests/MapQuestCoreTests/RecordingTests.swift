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
        XCTAssertEqual(recordings[0].start, base)
        XCTAssertEqual(recordings[0].end.timeIntervalSince(base), 599, accuracy: 0.05)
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
        XCTAssertEqual(log.recordings.map(\.start), [base, kept.start, recovered[1].start])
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
        log.records["tor"] = CaptureRecord(sightID: "tor", capturedAt: base.addingTimeInterval(-3_600), recordedAt: base.addingTimeInterval(200), celebrated: true)
        log.addPhoto(TakenPhoto(sightID: "dom", takenAt: base.addingTimeInterval(300), fileName: "dom-1.jpg"))
        log.addPhoto(TakenPhoto(sightID: "dom", takenAt: base.addingTimeInterval(320), fileName: "dom-2.jpg"))
        log.addPhoto(TakenPhoto(sightID: "tor", takenAt: base.addingTimeInterval(7_200), fileName: "tor-1.jpg"))
        log.stations["alex-u"] = CaptureRecord(sightID: "alex-u", capturedAt: base.addingTimeInterval(900), recordedAt: base.addingTimeInterval(900), celebrated: true)

        var recording = Recording(start: start, end: end)
        XCTAssertTrue(recording.attribute(log, achievements: ["cathedrals": base.addingTimeInterval(300), "later": base.addingTimeInterval(9_000)]))
        XCTAssertEqual(recording.events.map(\.kind), [.nearby, .discovered, .captured, .photo, .achievement, .photo, .station])
        XCTAssertEqual(recording.events(.photo).compactMap(\.fileName), ["dom-1.jpg", "dom-2.jpg"])
        XCTAssertEqual(recording.events(.discovered).map(\.id), ["dom"], "discoveries count when the sight was reached")
        XCTAssertEqual(recording.events(.achievement).map(\.id), ["cathedrals"])
        XCTAssertFalse(recording.attribute(log), "nothing twice")

        // A photo deleted later stays part of what happened.
        log.album.removeAll { $0.fileName == "dom-2.jpg" }
        XCTAssertFalse(recording.attribute(log))
        XCTAssertEqual(recording.events(.photo).count, 2)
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

    // MARK: Export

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
        XCTAssertEqual(try reader.recordings(), recordings)
        let restored = InMemoryDataStore()
        try await DataArchive.restorePositions(from: reader, into: restored)
        let fromV2 = try await DataArchive.restoreRecordings(from: reader, store: restored, captureLog: log)
        XCTAssertEqual(fromV2, recordings)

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
        XCTAssertEqual(recovered.recordings[1].events(.discovered).map(\.id), ["dom"])
    }
}
