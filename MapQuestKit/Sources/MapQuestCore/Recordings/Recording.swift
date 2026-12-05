import Foundation

/// One recording: from pressing record to stop – or, for the time before
/// recordings were kept, a stretch of the track recovered afterwards by time and
/// place (`RecordingRecovery`) – with its figures and everything that happened in it.
public struct Recording: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var start: Date
    public var end: Date
    /// Recovered from the track afterwards (`RecordingRecovery`), not recorded with the button.
    public var isRecovered: Bool
    /// Positions of the track in it.
    public var fixes: Int
    /// Distance walked (`TrackStatistics.walkedMeters`).
    public var walkedMeters: Double
    /// Where it went (`nil`: no valid position).
    public var bounds: GeoBoundingBox?
    /// The area it uncovered, per discovery layer (`DiscoveryLayerID` → m²), where computed
    /// (`RecordingDiscovery`). New parameters make a new layer, so a figure never goes stale.
    public var uncovered: [String: Double]
    /// What happened in it, in order of time.
    public var events: [RecordingEvent]

    public init(
        id: UUID = UUID(), start: Date, end: Date, isRecovered: Bool = false, fixes: Int = 0, walkedMeters: Double = 0,
        bounds: GeoBoundingBox? = nil, uncovered: [String: Double] = [:], events: [RecordingEvent] = []
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.isRecovered = isRecovered
        self.fixes = fixes
        self.walkedMeters = walkedMeters
        self.bounds = bounds
        self.uncovered = uncovered
        self.events = events
    }

    public var duration: TimeInterval { end.timeIntervalSince(start) }
    public var interval: DateInterval { DateInterval(start: start, end: max(start, end)) }
    public func contains(_ date: Date) -> Bool { date >= start && date <= end }

    /// The events of one kind.
    public func events(_ kind: RecordingEvent.Kind) -> [RecordingEvent] { events.filter { $0.kind == kind } }

    /// The track's figures of the recording (fixes, distance walked, where it went).
    public mutating func measure(_ points: [TrackPoint]) {
        fixes = points.count
        walkedMeters = TrackStatistics.walkedMeters(points)
        bounds = GeoBoundingBox(containing: points.lazy.filter(\.hasValidPosition).map(\.coordinate))
    }

    // MARK: Codable (lenient: later versions may add kinds of events)

    private enum CodingKeys: String, CodingKey {
        case id, start, end, isRecovered, fixes, walkedMeters, bounds, uncovered, events
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decode(Date.self, forKey: .end)
        isRecovered = try c.decodeIfPresent(Bool.self, forKey: .isRecovered) ?? false
        fixes = try c.decodeIfPresent(Int.self, forKey: .fixes) ?? 0
        walkedMeters = try c.decodeIfPresent(Double.self, forKey: .walkedMeters) ?? 0
        bounds = try c.decodeIfPresent(GeoBoundingBox.self, forKey: .bounds)
        uncovered = try c.decodeIfPresent([String: Double].self, forKey: .uncovered) ?? [:]
        events = (try c.decodeIfPresent([Lenient<RecordingEvent>].self, forKey: .events) ?? []).compactMap(\.value)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(isRecovered, forKey: .isRecovered)
        try c.encode(fixes, forKey: .fixes)
        try c.encode(walkedMeters, forKey: .walkedMeters)
        try c.encodeIfPresent(bounds, forKey: .bounds)
        try c.encode(uncovered, forKey: .uncovered)
        try c.encode(events, forKey: .events)
    }
}

/// Something that happened during a recording.
public struct RecordingEvent: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Came near a sight (a question mark on the map).
        case nearby
        /// Discovered a sight: reached it, its entry unlocked.
        case discovered
        /// Captured a sight: its first photo.
        case captured
        /// Took a photo of a sight.
        case photo
        /// Collected a station.
        case station
        /// Completed an achievement.
        case achievement
    }

    public var kind: Kind
    /// The sight, station or achievement.
    public var id: String
    public var date: Date
    /// The photo's file (`TakenPhoto.fileName`), for `.photo`.
    public var fileName: String?

    public init(kind: Kind, id: String, date: Date, fileName: String? = nil) {
        self.kind = kind
        self.id = id
        self.date = date
        self.fileName = fileName
    }
}

public extension Recording {
    /// Adds what the capture log holds for the recording's time, nothing twice: sights
    /// come near, discovered (when they were reached), captured, photos taken,
    /// stations collected, and the achievements `completed` (ID → when).
    /// Returns whether anything was added.
    @discardableResult
    mutating func attribute(_ log: CaptureLog, achievements completed: [String: Date] = [:]) -> Bool {
        var found: [RecordingEvent] = []
        for (id, date) in log.nearby where contains(date) {
            found.append(RecordingEvent(kind: .nearby, id: id, date: date))
        }
        for record in log.records.values where contains(record.capturedAt) {
            found.append(RecordingEvent(kind: .discovered, id: record.sightID, date: record.capturedAt))
        }
        for photo in log.photos.values where contains(photo.capturedAt) {
            found.append(RecordingEvent(kind: .captured, id: photo.sightID, date: photo.capturedAt))
        }
        for photo in log.album where contains(photo.takenAt) {
            found.append(RecordingEvent(kind: .photo, id: photo.sightID, date: photo.takenAt, fileName: photo.fileName))
        }
        for record in log.stations.values where contains(record.capturedAt) {
            found.append(RecordingEvent(kind: .station, id: record.sightID, date: record.capturedAt))
        }
        for (id, date) in completed where contains(date) {
            found.append(RecordingEvent(kind: .achievement, id: id, date: date))
        }
        let known = Set(events.map(EventKey.init))
        let added = found.filter { !known.contains(EventKey($0)) }
        guard !added.isEmpty else { return false }
        events = (events + added).sorted {
            ($0.date, Self.order($0.kind), $0.id, $0.fileName ?? "") < ($1.date, Self.order($1.kind), $1.id, $1.fileName ?? "")
        }
        return true
    }

    private static func order(_ kind: RecordingEvent.Kind) -> Int {
        RecordingEvent.Kind.allCases.firstIndex(of: kind) ?? 0
    }

    /// An event is the same when its kind, subject and photo are (its time may be corrected).
    private struct EventKey: Hashable {
        let kind: RecordingEvent.Kind
        let id: String
        let fileName: String?

        init(_ event: RecordingEvent) {
            kind = event.kind
            id = event.id
            fileName = event.fileName
        }
    }
}

/// The recordings of one data source, oldest first.
public struct RecordingLog: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version = RecordingLog.currentVersion
    public private(set) var recordings: [Recording] = []
    /// Whether the track from before recordings were kept has been searched for
    /// them (`RecordingRecovery`, once per data source).
    public var hasRecovered = false

    public init(recordings: [Recording] = [], hasRecovered: Bool = false) {
        self.recordings = recordings.sorted { $0.start < $1.start }
        self.hasRecovered = hasRecovered
    }

    public subscript(id: UUID) -> Recording? {
        recordings.first { $0.id == id }
    }

    /// Adds a recording, or replaces the one with its ID.
    public mutating func insert(_ recording: Recording) {
        recordings.removeAll { $0.id == recording.id }
        let index = recordings.firstIndex { $0.start > recording.start } ?? recordings.endIndex
        recordings.insert(recording, at: index)
    }

    /// Adds recovered recordings that overlap none there are (recovering twice adds nothing).
    /// Returns how many were added.
    @discardableResult
    public mutating func merge(recovered: [Recording]) -> Int {
        var added = 0
        for recording in recovered where !recordings.contains(where: { $0.id == recording.id || $0.interval.intersects(recording.interval) }) {
            insert(recording)
            added += 1
        }
        return added
    }

    public mutating func remove(_ id: UUID) {
        recordings.removeAll { $0.id == id }
    }

    /// Changes one recording in place; returns whether it was there.
    @discardableResult
    public mutating func update(_ id: UUID, _ change: (inout Recording) -> Void) -> Bool {
        guard let index = recordings.firstIndex(where: { $0.id == id }) else { return false }
        let start = recordings[index].start
        change(&recordings[index])
        if recordings[index].start != start {
            let recording = recordings[index]
            insert(recording)
        }
        return true
    }

    /// Adds the capture log's events to every recording; returns whether any changed.
    @discardableResult
    public mutating func attribute(_ log: CaptureLog, achievements completed: [String: Date] = [:]) -> Bool {
        var changed = false
        for index in recordings.indices where recordings[index].attribute(log, achievements: completed) {
            changed = true
        }
        return changed
    }

    // MARK: Codable (lenient about single damaged recordings)

    private enum CodingKeys: String, CodingKey {
        case version, recordings, hasRecovered
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        recordings = (try c.decodeIfPresent([Lenient<Recording>].self, forKey: .recordings) ?? [])
            .compactMap(\.value).sorted { $0.start < $1.start }
        hasRecovered = try c.decodeIfPresent(Bool.self, forKey: .hasRecovered) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(recordings, forKey: .recordings)
        try c.encode(hasRecovered, forKey: .hasRecovered)
    }

    /// The JSON of the log (ISO 8601 dates), as stored and exported.
    public func encoded(pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> RecordingLog {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(RecordingLog.self, from: data)
    }
}

/// The recordings of a data source as a JSON file (like `FileCaptureStore`).
public struct FileRecordingStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// The file for a data source in `directory` (the ID made file-name safe).
    public init(directory: URL, sourceID: String) {
        let safe = sourceID.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? String($0) : "_" }.joined()
        self.init(url: directory.appendingPathComponent("\(safe).json"))
    }

    /// An empty log if there is no file yet.
    public func load() throws -> RecordingLog {
        guard FileManager.default.fileExists(atPath: url.path) else { return RecordingLog() }
        return try RecordingLog.decode(Data(contentsOf: url))
    }

    public func save(_ log: RecordingLog) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try log.encoded().write(to: url, options: .atomic)
    }

    public func delete() throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}

/// Decodes a value, or nothing where it cannot (instead of failing the whole file).
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
