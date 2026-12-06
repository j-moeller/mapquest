import Foundation
import MapQuestCore

/// The recordings of the selected data source (menu › Recordings): one is kept
/// whenever recording stops, those from before recordings were kept are
/// recovered once from the track (`RecordingRecovery`), and each knows the area
/// it uncovered (`RecordingDiscovery`). Kept per data source as a JSON file
/// (`FileRecordingStore`), next to the capture logs.
@MainActor
final class RecordingLibrary: ObservableObject {
    /// The recordings, oldest first.
    @Published private(set) var log = RecordingLog()
    /// Old recordings are being looked for in the track.
    @Published private(set) var isRecovering = false
    /// Areas of recordings still to be worked out (while the list is shown).
    @Published private(set) var measuring: Int = 0
    private(set) var sourceID: String?
    private var file: FileRecordingStore?
    private(set) var discovery: RecordingDiscovery?
    private var store: (any MapQuestDataStore)?
    private var recovery: Task<Void, Never>?

    nonisolated static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MapQuest/Recordings") // not localized: a folder
    }

    var recordings: [Recording] { log.recordings }

    subscript(id: UUID) -> Recording? { log[id] }

    /// Follows the selected data source (after its store is open); reads its file
    /// again if it could not be read before.
    func select(sourceID: String, store: any MapQuestDataStore) {
        guard sourceID != self.sourceID || !isCurrent(store) || file == nil else { return }
        recovery?.cancel()
        recovery = nil
        isRecovering = false
        self.sourceID = sourceID
        self.store = store
        discovery = RecordingDiscovery(store: store)
        let file = FileRecordingStore(directory: Self.directory, sourceID: sourceID)
        do {
            log = try file.load()
            self.file = file
        } catch is DecodingError {
            // Damaged: kept aside, and the recordings recovered from the track instead.
            _ = try? file.moveAside()
            log = RecordingLog()
            self.file = file
        } catch {
            // Not readable now (e.g. the iPhone not unlocked since it started): nothing
            // is written over it or recovered; it is read again with the next reload.
            log = RecordingLog(hasRecovered: true)
            self.file = nil
        }
    }

    /// The recordings of any data source for an export: those in use, else its file. One
    /// that cannot be read fails the export – an export without the recordings would
    /// replace them with none when imported again.
    func logForExport(_ sourceID: String) throws -> RecordingLog {
        if sourceID == self.sourceID, file != nil { return log }
        return try FileRecordingStore(directory: Self.directory, sourceID: sourceID).load()
    }

    /// Writes the recordings; returns whether that worked.
    @discardableResult
    private func save() -> Bool {
        (try? file?.save(log)) != nil
    }

    /// Whether `store` is the selected data source's (it may change while work runs).
    private func isCurrent(_ store: any MapQuestDataStore) -> Bool {
        guard let current = self.store else { return false }
        return (current as AnyObject) === (store as AnyObject)
    }

    // MARK: Changes

    func add(_ recording: Recording) {
        log.insert(recording)
        save()
    }

    func update(_ id: UUID, _ change: (inout Recording) -> Void) {
        guard log.update(id, change) else { return }
        save()
    }

    /// Forgets a recording (its positions and discoveries stay); returns whether that
    /// was written.
    @discardableResult
    func remove(_ id: UUID) -> Bool {
        log.remove(id)
        let saved = save()
        deleteUnusedCaches()
        return saved
    }

    /// Makes two recordings one (`RecordingLog.join`) and returns it; `nil`, and nothing
    /// changed, unless both are there and that could be written.
    func join(_ first: UUID, _ second: UUID) -> Recording? {
        guard let file else { return nil }
        var joined = log
        guard let recording = joined.join(first, second), (try? file.save(joined)) != nil else { return nil }
        log = joined
        deleteUnusedCaches()
        return recording
    }

    /// The areas cached for recordings no longer there go.
    private func deleteUnusedCaches() {
        let discovery = self.discovery
        Task { try? await discovery?.deleteCaches(keeping: Set(self.log.recordings.map(\.id))) }
    }

    /// What the capture log says happened in the recordings (`running`: the recording
    /// under way, not kept yet).
    func attribute(_ captureLog: CaptureLog, achievements completed: [String: Date], running: DateInterval? = nil) {
        if log.attribute(captureLog, achievements: completed, running: running) { save() }
    }

    /// Replaces a data source's recordings (an import).
    func replace(with imported: RecordingLog, sourceID: String) {
        let file = FileRecordingStore(directory: Self.directory, sourceID: sourceID)
        try? file.save(imported)
        guard sourceID == self.sourceID else { return }
        recovery?.cancel()
        recovery = nil
        isRecovering = false
        log = imported
        self.file = file
        if let store { discovery = RecordingDiscovery(store: store) }
    }

    /// All data of the data source was deleted: no recordings, nothing to recover.
    func deleteAll(sourceID: String) {
        replace(with: RecordingLog(hasRecovered: true), sourceID: sourceID)
    }

    // MARK: Recovery

    /// Looks for the recordings in the track once per data source (`again`: once
    /// more, adding what is not there yet), outside the recording under way.
    func recover(again: Bool = false, excluding running: DateInterval?, then attribute: (@MainActor () -> Void)? = nil) {
        guard let store, let sourceID, again || !log.hasRecovered, recovery == nil else { return }
        isRecovering = true
        let kept = log.recordings.map(\.interval) + (running.map { [$0] } ?? [])
        recovery = Task { [weak self] in
            let found = try? await Task.detached(priority: .utility) {
                try await RecordingRecovery.recover(from: store, excluding: kept)
            }.value
            guard let self, !Task.isCancelled, self.sourceID == sourceID else { return }
            self.recovery = nil
            self.isRecovering = false
            guard let found else { return }
            self.log.merge(recovered: found)
            self.log.hasRecovered = true
            self.save()
            attribute?()
        }
    }

    // MARK: Areas

    /// The area a recording uncovered for a model's layer (cached in the store);
    /// its figure becomes the recording's (`Recording.measured`).
    func newArea(of recording: Recording, model: any DiscoveryModel,
                 progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> DiscoveredAreaSnapshot {
        guard let discovery, let store else { return .empty(layer: model.layer) }
        let area = try await discovery.newArea(of: recording, model: model, progress: progress)
        if isCurrent(store) { keep(area.totalAreaSquareMeters, of: recording.id, layer: model.layer) }
        return area
    }

    /// A recording's diff area figure for a layer.
    private func keep(_ squareMeters: Double, of id: UUID, layer: DiscoveryLayerID) {
        let key = layer.rawValue
        guard let recording = log[id], recording.uncovered[key] != squareMeters || !recording.measured.contains(key) else { return }
        update(id) {
            $0.uncovered[key] = squareMeters
            $0.measured.insert(key)
        }
    }

    /// Works out the diff area of recordings that have no such figure for the model's
    /// layer yet (none, or how much the whole area grew), newest first, one by one
    /// (while the list is shown: cancel the task to stop).
    func measureMissing(model: any DiscoveryModel) async {
        guard let store else { return }
        let key = model.layer.rawValue
        let missing = log.recordings.filter { !$0.measured.contains(key) }.reversed()
        measuring = missing.count
        defer { measuring = 0 }
        for recording in missing {
            guard !Task.isCancelled, isCurrent(store) else { return }
            // Only the figure: geometry is cached when a recording's map is opened.
            let area = try? await Task.detached(priority: .utility) {
                try await RecordingDiscovery(store: store).newArea(of: recording, model: model, caches: false)
            }.value
            guard let area, !Task.isCancelled, isCurrent(store) else { return }
            keep(area.totalAreaSquareMeters, of: recording.id, layer: model.layer)
            measuring -= 1
        }
    }
}
