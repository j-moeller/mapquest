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

    /// Follows the selected data source (after its store is open).
    func select(sourceID: String, store: any MapQuestDataStore) {
        guard sourceID != self.sourceID || !isCurrent(store) else { return }
        recovery?.cancel()
        recovery = nil
        isRecovering = false
        self.sourceID = sourceID
        self.store = store
        discovery = RecordingDiscovery(store: store)
        let file = FileRecordingStore(directory: Self.directory, sourceID: sourceID)
        self.file = file
        log = (try? file.load()) ?? RecordingLog()
    }

    /// The recordings of any data source (for exports).
    func log(for sourceID: String) -> RecordingLog {
        if sourceID == self.sourceID { return log }
        return (try? FileRecordingStore(directory: Self.directory, sourceID: sourceID).load()) ?? RecordingLog()
    }

    private func save() {
        try? file?.save(log)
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

    /// Forgets a recording (its positions and discoveries stay).
    func remove(_ id: UUID) {
        log.remove(id)
        save()
        let discovery = self.discovery
        Task { try? await discovery?.deleteCaches(keeping: Set(self.log.recordings.map(\.id))) }
    }

    /// What the capture log says happened in the recordings (added where missing).
    func attribute(_ captureLog: CaptureLog, achievements completed: [String: Date]) {
        if log.attribute(captureLog, achievements: completed) { save() }
    }

    /// Replaces a data source's recordings (an import).
    func replace(with imported: RecordingLog, sourceID: String) {
        try? FileRecordingStore(directory: Self.directory, sourceID: sourceID).save(imported)
        guard sourceID == self.sourceID else { return }
        recovery?.cancel()
        isRecovering = false
        log = imported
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
    /// its figure is kept with the recording if it had none.
    func newArea(of recording: Recording, model: any DiscoveryModel,
                 progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> DiscoveredAreaSnapshot {
        guard let discovery else { return .empty(layer: model.layer) }
        let area = try await discovery.newArea(of: recording, model: model, progress: progress)
        let key = model.layer.rawValue
        if log[recording.id]?.uncovered[key] == nil {
            update(recording.id) { $0.uncovered[key] = area.totalAreaSquareMeters }
        }
        return area
    }

    /// Works out the area of recordings that have no figure for the model's layer
    /// yet, newest first, one by one (while the list is shown: cancel the task to stop).
    func measureMissing(model: any DiscoveryModel) async {
        guard let store else { return }
        let key = model.layer.rawValue
        let missing = log.recordings.filter { $0.uncovered[key] == nil }.reversed()
        measuring = missing.count
        defer { measuring = 0 }
        for recording in missing {
            guard !Task.isCancelled, isCurrent(store) else { return }
            // Only the figure: geometry is cached when a recording's map is opened.
            let area = try? await Task.detached(priority: .utility) {
                try await RecordingDiscovery(store: store).newArea(of: recording, model: model, caches: false)
            }.value
            guard let area, !Task.isCancelled, isCurrent(store) else { return }
            update(recording.id) { $0.uncovered[key] = area.totalAreaSquareMeters }
            measuring -= 1
        }
    }
}
