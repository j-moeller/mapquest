import Foundation

/// Dates visits by the positions kept instead of the discovered area.
///
/// The area's date for a place (`PlaceCapture.captureDate`) is when the pieces
/// reaching it were first discovered – and where new area joins older area in a
/// tile, the merged piece keeps the older date: a sight reached today next to area
/// of last month got last month's date. The radius layer is the union of circles
/// around the positions kept (the recorder keeps exactly the positions it merges
/// into the layers), so the area first came within `tolerance` of a place when the
/// first position whose circle comes that close was kept: that position's time is
/// the date. It must lie between the area's date (the area cannot be younger than
/// its pieces) and when the app noticed (it cannot have reached it later); where no
/// position fits – a gap closed around the place (`DiscoveryEngine.gapFill`) – the
/// area's date stays and is marked as such (`CaptureRecord.exact` false), so it is
/// not looked at again. A store without any positions around the place cannot tell
/// (not this data source's, or not there yet): nothing is marked.
public enum VisitDating {
    /// The log keeps its dates to the second (cut): the bounds are this much wider.
    public static let precision: TimeInterval = 1
    /// How far around the reach positions show that the store has the place's
    /// (metres): beyond the circles and gaps they close (`DiscoveryEngine.gapSearchDistance`).
    public static let evidence: Double = 500

    /// Something in a capture log still dated by its area.
    public struct Request: Hashable, Sendable {
        public enum Kind: Hashable, Sendable {
            case discovered, nearby, station
        }

        public var kind: Kind
        public var id: String
        public var coordinate: GeoCoordinate
        /// The radius of the circles around the positions (metres).
        public var circleRadius: Double
        /// How far from the place the circles may end (metres), as `SightCapture` and `StationCapture` decide.
        public var tolerance: Double
        /// The area's date: the earliest it can be.
        public var area: Date
        /// When the app noticed: the latest it can be (unknown for older nearby marks).
        public var noticed: Date?

        public init(kind: Kind, id: String, coordinate: GeoCoordinate, circleRadius: Double, tolerance: Double,
                    area: Date, noticed: Date?) {
            self.kind = kind
            self.id = id
            self.coordinate = coordinate
            self.circleRadius = circleRadius
            self.tolerance = tolerance
            self.area = area
            self.noticed = noticed
        }

        /// How far from a position the area reaches the place (metres).
        public var reach: Double { circleRadius + tolerance }
    }

    /// What in the log is still dated by its area (`exact` not set), for the sights and
    /// stations known: discoveries (not those from afar: their photo dates them),
    /// nearby marks and stations, with the circles' radius and the tolerance
    /// `SightCapture` and `StationCapture` use. Nearby marks first (they bound discoveries).
    public static func requests(
        in log: CaptureLog, sights: [Sight], stations: [Station], circleRadius: Double, nearbyTolerance: Double
    ) -> [Request] {
        let sightsByID = Dictionary(sights.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let stationsByID = Dictionary(stations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var requests: [Request] = []
        for (id, date) in log.nearby where log.nearbyExact[id] == nil {
            guard let sight = sightsByID[id] else { continue }
            requests.append(Request(kind: .nearby, id: id, coordinate: sight.coordinate, circleRadius: circleRadius,
                                    tolerance: max(nearbyTolerance, sight.captureTolerance),
                                    area: date, noticed: log.nearbyNoticed[id]))
        }
        for record in log.records.values where record.exact == nil && record.fromAfar == nil {
            guard let sight = sightsByID[record.sightID] else { continue }
            requests.append(Request(kind: .discovered, id: record.sightID, coordinate: sight.coordinate,
                                    circleRadius: circleRadius, tolerance: sight.captureTolerance,
                                    area: record.capturedAt, noticed: record.recordedAt))
        }
        for record in log.stations.values where record.exact == nil {
            guard let station = stationsByID[record.sightID] else { continue }
            requests.append(Request(kind: .station, id: record.sightID, coordinate: station.coordinate,
                                    circleRadius: circleRadius, tolerance: station.captureTolerance,
                                    area: record.capturedAt, noticed: record.recordedAt))
        }
        return requests.sorted { ($0.kind == .nearby ? 0 : 1, $0.area, $0.id) < ($1.kind == .nearby ? 0 : 1, $1.area, $1.id) }
    }

    /// The positions around the place (`meters` beyond it) up to when the app noticed.
    private static func query(_ request: Request, meters: Double, from: Date?, limit: Int? = nil) -> LocationQuery {
        let point = GeoBoundingBox(minLatitude: request.coordinate.latitude, minLongitude: request.coordinate.longitude,
                                   maxLatitude: request.coordinate.latitude, maxLongitude: request.coordinate.longitude)
        let box = point.expanded(byMeters: meters)
        return LocationQuery(tiles: TileRange(covering: box, zoom: DiscoveryGrid.zoom), boundingBox: box, from: from,
                             to: request.noticed?.addingTimeInterval(precision), order: .chronological, limit: limit)
    }

    /// The time of the first position kept whose circle reaches the place – as the
    /// area does: the circle's polygon (`CircleDiscoveryModel`) within `tolerance` –
    /// between the area's date and when the app noticed, or nil if there is none.
    public static func date(of request: Request, in store: any LocationStore) async throws -> Date? {
        let samples = try await store.samples(matching: query(request, meters: request.reach + 1,
                                                              from: request.area.addingTimeInterval(-precision)))
        let point = WebMercator.project(request.coordinate)
        let circles = CircleDiscoveryModel(radius: request.circleRadius)
        // The distance first (it is measured a little differently): the circle decides.
        return samples.first { sample in
            sample.coordinate.distance(to: request.coordinate) <= request.reach + 1
                && PlaceCapture.reaches(point, tolerance: request.tolerance, in: [circles.circle(around: sample.coordinate)])
        }?.timestamp
    }

    /// Whether the store has positions around the place (`evidence`) from before the
    /// app noticed it: without them it cannot tell whether one fits.
    public static func hasPositions(around request: Request, in store: any LocationStore) async throws -> Bool {
        try await !store.samples(matching: query(request, meters: request.reach + evidence, from: nil, limit: 1)).isEmpty
    }

    /// The dates of the requests from the store (nil: none fits). Left out, to be asked
    /// again: what the store has no positions around, and – once it fails (offline,
    /// `failed`) or the task is cancelled – the rest.
    public static func dates(of requests: [Request], in store: any LocationStore) async
        -> (dates: [(Request, Date?)], failed: Bool) {
        var results: [(Request, Date?)] = []
        for request in requests {
            if Task.isCancelled { return (results, true) }
            do {
                if let date = try await date(of: request, in: store) {
                    results.append((request, date))
                } else if try await hasPositions(around: request, in: store) {
                    results.append((request, nil))
                }
            } catch {
                return (results, true)
            }
        }
        return (results, false)
    }

    /// Writes the dates into the log where the entry is still what was asked about:
    /// the position's time (`exact` true), or none fits (false: the area's date stays).
    /// A discovery is no earlier than when you came near, which it cannot precede: one
    /// whose area's date stays is lifted to it. Returns whether anything changed.
    @discardableResult
    public static func apply(_ results: [(Request, Date?)], to log: inout CaptureLog) -> Bool {
        var changed = false
        // Nearby marks first: an undated discovery is bounded by them.
        let ordered = results.filter { $0.0.kind == .nearby } + results.filter { $0.0.kind != .nearby }
        for (request, date) in ordered {
            switch request.kind {
            case .discovered:
                guard var record = log.records[request.id], record.exact == nil, record.capturedAt == request.area else { continue }
                if let date {
                    record.capturedAt = max(date, request.area)
                } else if let near = log.nearby[request.id] {
                    record.capturedAt = max(request.area, min(near, record.recordedAt))
                }
                record.exact = date != nil
                log.records[request.id] = record
            case .station:
                guard var record = log.stations[request.id], record.exact == nil, record.capturedAt == request.area else { continue }
                if let date { record.capturedAt = max(date, request.area) }
                record.exact = date != nil
                log.stations[request.id] = record
            case .nearby:
                guard log.nearby[request.id] == request.area, log.nearbyExact[request.id] == nil else { continue }
                if let date {
                    let near = max(date, request.area)
                    log.nearby[request.id] = near
                    // A discovery dated before (none fitted) is not earlier either.
                    if var record = log.records[request.id], record.exact == false {
                        record.capturedAt = max(record.capturedAt, min(near, record.recordedAt))
                        log.records[request.id] = record
                    }
                }
                log.nearbyExact[request.id] = date != nil
            }
            changed = true
        }
        return changed
    }
}
