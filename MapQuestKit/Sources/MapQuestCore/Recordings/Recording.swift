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
    /// The area it uncovered, per discovery layer (`DiscoveryLayerID` → m²). New
    /// parameters make a new layer, so a figure never goes stale. For the layers in
    /// `measured` it is the diff area, worked out from its positions
    /// (`RecordingDiscovery`); for the others, how much the whole area grew while it
    /// ran (shown at once when it ends; building data or a layer worked out again
    /// meanwhile can make that differ).
    public var uncovered: [String: Double]
    /// The layers whose `uncovered` figure is the diff area.
    public var measured: Set<String>
    /// What happened in it, in order of time.
    public var events: [RecordingEvent]

    public init(
        id: UUID = UUID(), start: Date, end: Date, isRecovered: Bool = false, fixes: Int = 0, walkedMeters: Double = 0,
        bounds: GeoBoundingBox? = nil, uncovered: [String: Double] = [:], measured: Set<String> = [], events: [RecordingEvent] = []
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.isRecovered = isRecovered
        self.fixes = fixes
        self.walkedMeters = walkedMeters
        self.bounds = bounds
        self.uncovered = uncovered
        self.measured = measured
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
        case id, start, end, isRecovered, fixes, walkedMeters, bounds, uncovered, measured, events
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
        measured = try c.decodeIfPresent(Set<String>.self, forKey: .measured) ?? []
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
        try c.encode(measured.sorted(), forKey: .measured)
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
    /// When something the discovered area found happened, as far as recordings go
    /// (`recordings`: their times). The area's date (`area`, `PlaceCapture`) is when
    /// the area that reached it was first discovered – where new area joined older
    /// area, the older one's, so it can be days early. What the app noticed while a
    /// recording ran (`noticed`) happened then; anything else (e.g. found when the
    /// area was worked out again, after an import) is dated by its area.
    static func eventDate(area: Date, noticed: Date?, recordings: [DateInterval]) -> Date {
        guard let noticed, recordings.contains(where: { $0.contains(noticed) }) else { return area }
        return noticed
    }

    /// When the capture log's places were captured, as far as recordings go – what
    /// achievements count: sights by their first photo, stations by `eventDate`.
    static func captureDates(_ log: CaptureLog, recordings: [DateInterval]) -> [String: Date] {
        var dates = log.stations.mapValues { eventDate(area: $0.capturedAt, noticed: $0.recordedAt, recordings: recordings) }
        for (id, photo) in log.photos { dates[id] = photo.capturedAt }
        return dates
    }

    /// Everything the capture log holds, dated for recordings (`recordings`: the times
    /// of all of them): sights come near and discovered and stations collected
    /// (`eventDate`), sights captured and photos taken, and the achievements
    /// `completed` (ID → when, from `captureDates`).
    static func events(in log: CaptureLog, achievements completed: [String: Date] = [:],
                       recordings: [DateInterval]) -> [RecordingEvent] {
        var events: [RecordingEvent] = []
        for (id, date) in log.nearby {
            let date = eventDate(area: date, noticed: log.nearbyNoticed[id], recordings: recordings)
            events.append(RecordingEvent(kind: .nearby, id: id, date: date))
        }
        for record in log.records.values {
            let date = eventDate(area: record.capturedAt, noticed: record.recordedAt, recordings: recordings)
            events.append(RecordingEvent(kind: .discovered, id: record.sightID, date: date))
        }
        for photo in log.photos.values {
            events.append(RecordingEvent(kind: .captured, id: photo.sightID, date: photo.capturedAt))
        }
        for photo in log.album {
            events.append(RecordingEvent(kind: .photo, id: photo.sightID, date: photo.takenAt, fileName: photo.fileName))
        }
        for record in log.stations.values {
            let date = eventDate(area: record.capturedAt, noticed: record.recordedAt, recordings: recordings)
            events.append(RecordingEvent(kind: .station, id: record.sightID, date: date))
        }
        for (id, date) in completed {
            events.append(RecordingEvent(kind: .achievement, id: id, date: date))
        }
        return events
    }

    /// The kinds of events the capture log dates by the discovered area: worked out
    /// anew each time (a correction moves them); the others are kept once added.
    static let datedByArea: Set<RecordingEvent.Kind> = [.nearby, .discovered, .station, .achievement]

    /// Takes the capture log's events (`others`: the times of the other recordings)
    /// for the recording's time. Returns whether anything changed.
    @discardableResult
    mutating func attribute(_ log: CaptureLog, achievements completed: [String: Date] = [:], others: [DateInterval] = []) -> Bool {
        attribute(Self.events(in: log, achievements: completed, recordings: others + [interval]))
    }

    /// Takes the events (`events(in:)`) in the recording's time: those dated by the
    /// discovered area as they are now, sights captured and photos taken where
    /// missing (kept even if the photo is deleted). Returns whether anything changed.
    @discardableResult
    mutating func attribute(_ dated: [RecordingEvent]) -> Bool {
        let inside = dated.filter { contains($0.date) }
        var updated = events.filter { !Self.datedByArea.contains($0.kind) }
        let known = Set(updated.map(EventKey.init))
        updated += inside.filter { !Self.datedByArea.contains($0.kind) && !known.contains(EventKey($0)) }
        updated += inside.filter { Self.datedByArea.contains($0.kind) }
        updated.sort {
            ($0.date, Self.order($0.kind), $0.id, $0.fileName ?? "") < ($1.date, Self.order($1.kind), $1.id, $1.fileName ?? "")
        }
        guard !Self.sameEvents(updated, events) else { return false }
        events = updated
        return true
    }

    /// The same events, their times to the millisecond (as files keep them).
    private static func sameEvents(_ a: [RecordingEvent], _ b: [RecordingEvent]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { x, y in
            x.kind == y.kind && x.id == y.id && x.fileName == y.fileName && abs(x.date.timeIntervalSince(y.date)) < 0.002
        }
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

    /// Gives every recording the capture log's events in its time (the achievements
    /// `completed`: ID → when, from `Recording.captureDates`; `running`: a recording
    /// under way, not kept yet). Returns whether any changed.
    @discardableResult
    public mutating func attribute(_ log: CaptureLog, achievements completed: [String: Date] = [:], running: DateInterval? = nil) -> Bool {
        let dated = Recording.events(in: log, achievements: completed, recordings: intervals + (running.map { [$0] } ?? []))
        var changed = false
        for index in recordings.indices where recordings[index].attribute(dated) {
            changed = true
        }
        return changed
    }

    /// The recordings' times.
    public var intervals: [DateInterval] { recordings.map(\.interval) }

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

    /// The JSON of the log (ISO 8601 dates to the millisecond), as stored and exported.
    public func encoded(pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(Self.preciseDates))
        }
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys]
        return try encoder.encode(self)
    }

    /// Reads the JSON of a log (dates with or without fractions of a second).
    public static func decode(_ data: Data) throws -> RecordingLog {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = try? preciseDates.parse(text) { return date }
            if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date: \(text)") // not localized
        }
        return try decoder.decode(RecordingLog.self, from: data)
    }

    /// ISO 8601 with milliseconds: a recording's times must not cut off the
    /// positions at its ends (`RecordingDiscovery`).
    static let preciseDates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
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

    /// Moves a file that cannot be read out of the way, next to it
    /// (`<name>.damaged-<time>.json`), so that nothing is written over it. Returns where.
    @discardableResult
    public func moveAside(now: Date = Date()) throws -> URL {
        let name = url.deletingPathExtension().lastPathComponent + ".damaged-\(Int(now.timeIntervalSince1970))" // not localized: a file name
        let aside = url.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension(url.pathExtension)
        try FileManager.default.moveItem(at: url, to: aside)
        return aside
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
