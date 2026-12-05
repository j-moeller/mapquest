import Foundation

/// Finds the recordings in a track that was kept before recordings were: the
/// track is cut where it pauses long, or pauses briefly and continues far away
/// (recording was off on the way). Approximate by nature: a long rest during one
/// walk makes two recordings of it.
public enum RecordingRecovery {
    public struct Configuration: Hashable, Sendable {
        /// A pause this long always ends a recording (seconds).
        public var maximumPause: TimeInterval
        /// A shorter pause ends it as well when the track goes on at least
        /// `jumpDistance` metres away (seconds).
        public var jumpPause: TimeInterval
        public var jumpDistance: Double
        /// Shorter stretches, or ones with fewer positions, are not recordings.
        public var minimumDuration: TimeInterval
        public var minimumFixes: Int

        public init(maximumPause: TimeInterval = 20 * 60, jumpPause: TimeInterval = 3 * 60, jumpDistance: Double = 500,
                    minimumDuration: TimeInterval = 120, minimumFixes: Int = 10) {
            self.maximumPause = maximumPause
            self.jumpPause = jumpPause
            self.jumpDistance = jumpDistance
            self.minimumDuration = minimumDuration
            self.minimumFixes = minimumFixes
        }
    }

    /// Cuts chronological track points into recordings as they come.
    public struct Segmenter: Sendable {
        public let configuration: Configuration
        private var start: Date?
        private var lastTime: Int64 = .min
        private var lastPosition: GeoCoordinate?
        private var fixes = 0
        private var walk = TrackStatistics.WalkTracer()
        private var bounds: GeoBoundingBox?

        public init(configuration: Configuration = Configuration()) {
            self.configuration = configuration
        }

        /// Takes the next point; returns the recording it ended, if any.
        public mutating func add(_ point: TrackPoint) -> Recording? {
            guard point.time > lastTime else { return nil }  // the same fix twice, or out of order
            var ended: Recording?
            if start != nil {
                let pause = Double(point.time - lastTime) / 10
                let jumped = pause >= configuration.jumpPause && point.hasValidPosition
                    && (lastPosition.map { $0.distance(to: point.coordinate) >= configuration.jumpDistance } ?? false)
                if pause >= configuration.maximumPause || jumped {
                    ended = flush()
                }
            }
            if start == nil { start = point.timestamp }
            lastTime = point.time
            fixes += 1
            walk.add(point)
            if point.hasValidPosition {
                let coordinate = point.coordinate
                lastPosition = coordinate
                let box = GeoBoundingBox(minLatitude: coordinate.latitude, minLongitude: coordinate.longitude,
                                         maxLatitude: coordinate.latitude, maxLongitude: coordinate.longitude)
                bounds = bounds?.union(box) ?? box
            }
            return ended
        }

        /// Ends the recording under way (e.g. at the end of the track); returns it
        /// if it is long enough.
        public mutating func flush() -> Recording? {
            defer {
                start = nil
                lastPosition = nil
                fixes = 0
                walk = TrackStatistics.WalkTracer()
                bounds = nil
            }
            guard let start, lastTime != .min else { return nil }
            let end = Date(timeIntervalSince1970: Double(lastTime) / 10)
            guard end.timeIntervalSince(start) >= configuration.minimumDuration, fixes >= configuration.minimumFixes else { return nil }
            // Track times are rounded to 0.1 s; the positions kept have their exact times,
            // which the recording must include (`RecordingDiscovery`).
            let margin = RecordingRecovery.timeMargin
            return Recording(
                id: RecordingRecovery.id(start: start), start: start.addingTimeInterval(-margin), end: end.addingTimeInterval(margin),
                isRecovered: true, fixes: fixes, walkedMeters: walk.meters, bounds: bounds
            )
        }
    }

    /// The recordings in a list of chronological points (outside `excluded`).
    public static func recordings(in points: [TrackPoint], excluding excluded: [DateInterval] = [],
                                  configuration: Configuration = Configuration()) -> [Recording] {
        var cutter = Cutter(excluded: excluded, configuration: configuration)
        for point in points { cutter.add(point) }
        return cutter.finish()
    }

    /// The recordings in a store's track, outside the `excluded` intervals (the
    /// recordings kept, the one under way). Reads the track segment by segment.
    public static func recover(from store: any TrackStore, excluding excluded: [DateInterval] = [],
                               configuration: Configuration = Configuration()) async throws -> [Recording] {
        var cutter = Cutter(excluded: excluded, configuration: configuration)
        for segment in try await store.trackSegments(overlapping: nil, intersecting: nil) {
            try Task.checkCancellation()
            for point in try segment.points() { cutter.add(point) }
        }
        return cutter.finish()
    }

    /// How much a recovered recording reaches beyond its first and last track times:
    /// half the track's time step.
    public static let timeMargin: TimeInterval = 0.05

    /// A recovered recording's ID follows from its start (its first track time), so
    /// that recovering again finds the same recordings ("MQREC" + the start in deciseconds).
    public static func id(start: Date) -> UUID {
        let time = UInt64(bitPattern: Int64((start.timeIntervalSince1970 * 10).rounded())).bigEndian
        var bytes = [UInt8](repeating: 0, count: 16)
        let tag: [UInt8] = [0x4D, 0x51, 0x52, 0x45, 0x43, 0x00, 0x00, 0x00]
        for i in 0..<8 { bytes[i] = tag[i] }
        withUnsafeBytes(of: time) { raw in for i in 0..<8 { bytes[8 + i] = raw[i] } }
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// The segmenter, with time spans to leave out (they end a recording as well).
    private struct Cutter {
        var segmenter: Segmenter
        let excluded: [DateInterval]
        var next = 0
        var found: [Recording] = []

        init(excluded: [DateInterval], configuration: Configuration) {
            segmenter = Segmenter(configuration: configuration)
            self.excluded = excluded.sorted { $0.start < $1.start }
        }

        mutating func add(_ point: TrackPoint) {
            let time = point.timestamp
            while next < excluded.count, excluded[next].end < time { next += 1 }
            if next < excluded.count, excluded[next].contains(time) {
                if let recording = segmenter.flush() { found.append(recording) }
                return
            }
            if let recording = segmenter.add(point) { found.append(recording) }
        }

        mutating func finish() -> [Recording] {
            if let recording = segmenter.flush() { found.append(recording) }
            return found
        }
    }
}
