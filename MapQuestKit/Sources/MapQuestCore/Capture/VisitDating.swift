import Foundation

/// Dates visits by the positions kept instead of the discovered area.
///
/// The area's date for a place (`PlaceCapture.captureDate`) is when the pieces
/// reaching it were first discovered – and where new area joins older area in a
/// tile, the merged piece keeps the older date: a sight reached today next to area
/// of last month got last month's date. The radius layer is the union of circles
/// around the positions kept (the recorder keeps exactly the positions it merges
/// into the layers), so the area first came within `tolerance` of a place when the
/// first position within `circleRadius + tolerance` of it was kept: that position's
/// time is the date. It must lie between the area's date (the area cannot be
/// younger than its pieces) and when the app noticed (it cannot have reached it
/// later); where no position fits – a gap closed around the place
/// (`DiscoveryEngine.gapFill`), positions not there any more – the area's date stays
/// and is marked as such (`CaptureRecord.exact` false), so it is not looked at again.
public enum VisitDating {
    /// Added to the reach for the circles' polygons and their simplification (metres).
    public static let margin: Double = 2
    /// The log keeps its dates to the second (cut): the bounds are this much wider.
    public static let precision: TimeInterval = 1

    /// Something in a capture log still dated by its area.
    public struct Request: Hashable, Sendable {
        public enum Kind: Hashable, Sendable {
            case discovered, nearby, station
        }

        public var kind: Kind
        public var id: String
        public var coordinate: GeoCoordinate
        /// How far from a position the area reaches the place (metres).
        public var reach: Double
        /// The area's date: the earliest it can be.
        public var area: Date
        /// When the app noticed: the latest it can be (unknown for older nearby marks).
        public var noticed: Date?

        public init(kind: Kind, id: String, coordinate: GeoCoordinate, reach: Double, area: Date, noticed: Date?) {
            self.kind = kind
            self.id = id
            self.coordinate = coordinate
            self.reach = reach
            self.area = area
            self.noticed = noticed
        }
    }

    /// What in the log is still dated by its area (`exact` not set), for the sights and
    /// stations known: discoveries (not those from afar: their photo dates them),
    /// nearby marks and stations, with how far from a position the radius layer
    /// (circles of `circleRadius`) reaches them – as `SightCapture` decides.
    public static func requests(
        in log: CaptureLog, sights: [Sight], stations: [Station], circleRadius: Double, nearbyTolerance: Double
    ) -> [Request] {
        let sightsByID = Dictionary(sights.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let stationsByID = Dictionary(stations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var requests: [Request] = []
        for record in log.records.values where record.exact == nil && record.fromAfar == nil {
            guard let sight = sightsByID[record.sightID] else { continue }
            requests.append(Request(kind: .discovered, id: record.sightID, coordinate: sight.coordinate,
                                    reach: circleRadius + sight.captureTolerance + margin,
                                    area: record.capturedAt, noticed: record.recordedAt))
        }
        for (id, date) in log.nearby where log.nearbyExact[id] == nil {
            guard let sight = sightsByID[id] else { continue }
            requests.append(Request(kind: .nearby, id: id, coordinate: sight.coordinate,
                                    reach: circleRadius + max(nearbyTolerance, sight.captureTolerance) + margin,
                                    area: date, noticed: log.nearbyNoticed[id]))
        }
        for record in log.stations.values where record.exact == nil {
            guard let station = stationsByID[record.sightID] else { continue }
            requests.append(Request(kind: .station, id: record.sightID, coordinate: station.coordinate,
                                    reach: circleRadius + station.captureTolerance + margin,
                                    area: record.capturedAt, noticed: record.recordedAt))
        }
        return requests.sorted { ($0.area, $0.id) < ($1.area, $1.id) }
    }

    /// The time of the first position kept within reach of the place between the
    /// area's date and when the app noticed, or nil if there is none.
    public static func date(of request: Request, in store: any LocationStore) async throws -> Date? {
        let point = GeoBoundingBox(minLatitude: request.coordinate.latitude, minLongitude: request.coordinate.longitude,
                                   maxLatitude: request.coordinate.latitude, maxLongitude: request.coordinate.longitude)
        let box = point.expanded(byMeters: request.reach)
        let samples = try await store.samples(matching: LocationQuery(
            tiles: TileRange(covering: box, zoom: DiscoveryGrid.zoom), boundingBox: box,
            from: request.area.addingTimeInterval(-precision),
            to: request.noticed?.addingTimeInterval(precision), order: .chronological
        ))
        return samples.first { $0.coordinate.distance(to: request.coordinate) <= request.reach }?.timestamp
    }

    /// The dates of the requests from the store; those it could not answer (an error)
    /// are left out, to be asked again.
    public static func dates(of requests: [Request], in store: any LocationStore) async -> [(Request, Date?)] {
        var results: [(Request, Date?)] = []
        for request in requests {
            if Task.isCancelled { break }
            do {
                results.append((request, try await date(of: request, in: store)))
            } catch {
                continue
            }
        }
        return results
    }

    /// Writes the dates into the log where the entry is still what was asked about:
    /// the position's time (`exact` true), or none fits (false: the area's date stays –
    /// for a discovery no earlier than when you came near, which it cannot precede).
    /// Returns whether anything changed.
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
                if let date { log.nearby[request.id] = max(date, request.area) }
                log.nearbyExact[request.id] = date != nil
            }
            changed = true
        }
        return changed
    }
}
