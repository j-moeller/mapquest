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

    /// Two recordings as one (e.g. one stopped by mistake and the one started again
    /// after it), under a new ID – the diff area cached for each is not the whole one's.
    /// It runs from the first start to the last end, with the fixes and the distance
    /// walked of both: the pause between them adds none (no positions, and the walked
    /// line breaks after `TrackStatistics.walkingGap`). The area uncovered is the sum
    /// until it is worked out anew (`measured` is empty; in the diff area, what one
    /// uncovered again of the other counts once), the events both have until the capture
    /// log is attributed again.
    public func joined(with other: Recording) -> Recording {
        var joined = Recording(
            start: min(start, other.start), end: max(end, other.end), isRecovered: isRecovered && other.isRecovered,
            fixes: fixes + other.fixes, walkedMeters: walkedMeters + other.walkedMeters,
            bounds: bounds.map { box in other.bounds.map(box.union) ?? box } ?? other.bounds,
            uncovered: uncovered.merging(other.uncovered, uniquingKeysWith: +)
        )
        _ = joined.take(events + other.events)
        return joined
    }

    // MARK: Codable (lenient: later versions may add kinds of events)
    //
    // `start` and `end` are whole seconds – start cut, end rounded up, so that they hold
    // the recording – as the first version with recordings reads them (it drops a
    // recording whose times have fractions); `preciseStart` and `preciseEnd` keep them to
    // the millisecond (`RecordingLog.preciseDates`). Files in between have milliseconds in
    // `start` and `end`.

    private enum CodingKeys: String, CodingKey {
        case id, start, end, preciseStart, preciseEnd, isRecovered, fixes, walkedMeters, bounds, uncovered, measured, events
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        func precise(_ key: CodingKeys) throws -> Date? {
            try c.decodeIfPresent(String.self, forKey: key).flatMap { try? RecordingLog.preciseDates.parse($0) }
        }
        start = try precise(.preciseStart) ?? c.decode(Date.self, forKey: .start)
        end = try precise(.preciseEnd) ?? c.decode(Date.self, forKey: .end)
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
        let seconds = { (date: Date, rule: FloatingPointRoundingRule) in Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(rule)) }
        try c.encode(seconds(start, .down), forKey: .start)
        try c.encode(seconds(end, .up), forKey: .end)
        try c.encode(start.formatted(RecordingLog.preciseDates), forKey: .preciseStart)
        try c.encode(end.formatted(RecordingLog.preciseDates), forKey: .preciseEnd)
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
    /// The capture log keeps its dates to the second, cut (not rounded): they may lie
    /// up to this much before what they stand for.
    static let captureLogPrecision: TimeInterval = 1

    /// Which of the intervals a capture log time belongs to, as the log keeps it (cut
    /// to the second, so that it belongs to the same one before and after it is saved):
    /// the one containing that second, else one starting within it; nil if none.
    static func index(of date: Date, in intervals: [DateInterval]) -> Int? {
        let second = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / captureLogPrecision).rounded(.down) * captureLogPrecision)
        if let index = intervals.firstIndex(where: { $0.contains(second) }) { return index }
        return intervals.firstIndex { $0.start > second && $0.start.timeIntervalSince(second) < captureLogPrecision }
    }

    /// When something the discovered area found happened, as far as recordings go
    /// (`recordings`: their times). An `exact` date is the position that reached it
    /// (`VisitDating`). Otherwise it is the area's date (`PlaceCapture`), which can be
    /// days early where new area joined older area: what the app noticed while a
    /// recording ran (`noticed`) is dated then, anything else by its area.
    static func eventDate(_ date: Date, exact: Bool, noticed: Date?, recordings: [DateInterval]) -> Date {
        guard !exact, let noticed, index(of: noticed, in: recordings) != nil else { return date }
        return noticed
    }

    /// When the capture log's places were captured, as far as recordings go – what
    /// achievements count: sights by their first photo, stations by `eventDate`.
    static func captureDates(_ log: CaptureLog, recordings: [DateInterval]) -> [String: Date] {
        var dates = log.stations.mapValues {
            eventDate($0.capturedAt, exact: $0.exact == true, noticed: $0.recordedAt, recordings: recordings)
        }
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
            let date = eventDate(date, exact: log.nearbyExact[id] == true, noticed: log.nearbyNoticed[id], recordings: recordings)
            events.append(RecordingEvent(kind: .nearby, id: id, date: date))
        }
        for record in log.records.values {
            let date = eventDate(record.capturedAt, exact: record.exact == true, noticed: record.recordedAt, recordings: recordings)
            events.append(RecordingEvent(kind: .discovered, id: record.sightID, date: date))
        }
        for photo in log.photos.values {
            events.append(RecordingEvent(kind: .captured, id: photo.sightID, date: photo.capturedAt))
        }
        for photo in log.album {
            events.append(RecordingEvent(kind: .photo, id: photo.sightID, date: photo.takenAt, fileName: photo.fileName))
        }
        for record in log.stations.values {
            let date = eventDate(record.capturedAt, exact: record.exact == true, noticed: record.recordedAt, recordings: recordings)
            events.append(RecordingEvent(kind: .station, id: record.sightID, date: date))
        }
        for (id, date) in completed {
            events.append(RecordingEvent(kind: .achievement, id: id, date: date))
        }
        return events
    }

    /// Takes the capture log's events in the recording's time (`others`: the times of
    /// the other recordings), as the log has them now. Returns whether anything changed.
    @discardableResult
    mutating func attribute(_ log: CaptureLog, achievements completed: [String: Date] = [:], others: [DateInterval] = []) -> Bool {
        let intervals = others + [interval]
        let own = Self.events(in: log, achievements: completed, recordings: intervals)
            .filter { Self.index(of: $0.date, in: intervals) == intervals.count - 1 }
        return take(own)
    }

    /// Takes these events as what happened in it: worked out from the capture log as it
    /// is now – a correction moves an event, and what the log no longer has (a photo
    /// deleted, captures reset) is gone. Returns whether anything changed.
    @discardableResult
    mutating func take(_ new: [RecordingEvent]) -> Bool {
        let sorted = new.sorted {
            ($0.date, Self.order($0.kind), $0.id, $0.fileName ?? "") < ($1.date, Self.order($1.kind), $1.id, $1.fileName ?? "")
        }
        guard !Self.sameEvents(sorted, events) else { return false }
        events = sorted
        return true
    }

    /// The same events, their times to the second (as files keep them).
    private static func sameEvents(_ a: [RecordingEvent], _ b: [RecordingEvent]) -> Bool {
        let second = { (date: Date) in date.timeIntervalSince1970.rounded(.down) }
        return a.count == b.count && zip(a, b).allSatisfy { x, y in
            x.kind == y.kind && x.id == y.id && x.fileName == y.fileName && second(x.date) == second(y.date)
        }
    }

    private static func order(_ kind: RecordingEvent.Kind) -> Int {
        RecordingEvent.Kind.allCases.firstIndex(of: kind) ?? 0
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

    /// Makes two recordings one (`Recording.joined(with:)`) and returns it; `nil`, and
    /// nothing changed, unless both are there.
    @discardableResult
    public mutating func join(_ first: UUID, _ second: UUID) -> Recording? {
        guard first != second, let a = self[first], let b = self[second] else { return nil }
        let joined = a.joined(with: b)
        remove(first)
        remove(second)
        insert(joined)
        return joined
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

    /// Gives every recording the capture log's events in its time, as the log has them
    /// now (the achievements `completed`: ID → when, from `Recording.captureDates`;
    /// `running`: a recording under way, not kept yet). Returns whether any changed.
    @discardableResult
    public mutating func attribute(_ log: CaptureLog, achievements completed: [String: Date] = [:], running: DateInterval? = nil) -> Bool {
        let intervals = self.intervals + (running.map { [$0] } ?? [])
        var own = [[RecordingEvent]](repeating: [], count: recordings.count)
        for event in Recording.events(in: log, achievements: completed, recordings: intervals) {
            guard let index = Recording.index(of: event.date, in: intervals), index < recordings.count else { continue }
            own[index].append(event)
        }
        var changed = false
        for index in recordings.indices where recordings[index].take(own[index]) {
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

    /// The JSON of the log, as stored and exported: ISO 8601 dates in whole seconds (cut),
    /// which every version reads, the recordings' own times also to the millisecond
    /// (`Recording.preciseStart`, `preciseEnd`). Events keep the second the capture log has.
    public func encoded(pretty: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys]
        return try encoder.encode(self)
    }

    /// Reads the JSON of a log (dates with or without fractions of a second, as files
    /// in between have them).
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
        try DamagedFile.moveAside(url, now: now)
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
