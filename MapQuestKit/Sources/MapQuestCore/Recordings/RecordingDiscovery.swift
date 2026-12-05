import Foundation

/// The area a recording uncovered: what the positions kept during it revealed
/// that those kept before it had not.
///
/// The positions kept (`LocationStore`) are the ones that revealed something new,
/// so the area before a recording, near it, is rebuilt from the positions kept
/// before it within reach of its own (twice the model's reach around them), and
/// the recording's positions are added on top; the difference, tile by tile, is
/// the new area. Results are cached as store layers
/// (`<layer>@rec:<recording ID>`, with data watermarks like the days of
/// `PeriodDiscovery`, so new building data invalidates them).
public actor RecordingDiscovery {
    public nonisolated let store: any MapQuestDataStore
    /// Results without pieces (nothing new), which the store cannot hold.
    private var empty: Set<DiscoveryLayerID> = []

    public init(store: any MapQuestDataStore) {
        self.store = store
    }

    /// The layer under which a recording's new area is cached.
    public nonisolated func cacheLayer(of recording: UUID, model: any DiscoveryModel) -> DiscoveryLayerID {
        DiscoveryLayerID("\(model.layer.rawValue)\(Self.marker)\(recording.uuidString)")
    }

    static let marker = "@rec:"

    /// Positions this close (seconds) before a recording's start or after its end are
    /// its own: its times may be less precise than theirs (recovered ones come from
    /// the track's 0.1 s steps; files from before milliseconds were kept have whole
    /// seconds). Only a recording started again within a second shares area this way.
    public static let timeSlack: TimeInterval = 1

    /// The area the recording uncovered for the model's layer; `caches`: keep the
    /// result in the store (not needed for its figure alone). `progress`: positions done / to do.
    public func newArea(
        of recording: Recording, model: any DiscoveryModel, caches: Bool = true, progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> DiscoveredAreaSnapshot {
        let layer = cacheLayer(of: recording.id, model: model)
        if empty.contains(layer) { return .empty(layer: model.layer) }
        if let cached = try await cached(layer, model: model) { return cached }

        let slack = Self.timeSlack
        let during = try await store.samples(matching: LocationQuery(
            from: recording.start.addingTimeInterval(-slack), to: recording.end.addingTimeInterval(slack)
        ))
        guard let box = GeoBoundingBox(containing: during.map(\.coordinate)) else {
            empty.insert(layer)
            return .empty(layer: model.layer)
        }
        let near = box.expanded(byMeters: 2 * model.maximumReach + 10)
        let before = try await store.samples(matching: LocationQuery(
            tiles: TileRange(covering: near, zoom: DiscoveryGrid.zoom), boundingBox: near, to: recording.start.addingTimeInterval(-slack)
        ))
        let scratch = InMemoryDataStore()
        let (area, _) = try await Self.newArea(during: during, before: before, model: model, scratch: scratch, progress: progress)
        try Task.checkCancellation()
        if area.piecesByTile.isEmpty {
            empty.insert(layer)
        } else if caches {
            let pieces = area.piecesByTile.values.flatMap { $0 }.map { piece -> DiscoveredPiece in
                var piece = piece
                piece.layer = layer
                return piece
            }
            let versions = await scratch.dataVersions(layer: model.layer)
            try await store.replaceLayer(layer, with: pieces, dataVersions: versions)
        }
        return area
    }

    /// The area `during` revealed beyond what `before` had (both: positions kept).
    /// Returns it with the whole area after them.
    public static func newArea(
        during: [LocationSample], before: [LocationSample], model: any DiscoveryModel,
        scratch: InMemoryDataStore = InMemoryDataStore(), progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> (new: DiscoveredAreaSnapshot, after: DiscoveredAreaSnapshot) {
        let engine = DiscoveryEngine(model: model, store: scratch)
        let total = before.count + during.count
        try await engine.rebuild(from: before) { done, _ in progress?(done, total) }
        let old = await engine.snapshot()
        let ordered = during.sorted { ($0.timestamp, $0.id.uuidString) < ($1.timestamp, $1.id.uuidString) }
        for (index, sample) in ordered.enumerated() {
            try Task.checkCancellation()
            try await engine.process(sample)
            progress?(before.count + index + 1, total)
        }
        let after = await engine.snapshot()
        return (difference(after, minus: old, layer: model.layer), after)
    }

    /// New area narrower than this is no area: where the engine simplified the old
    /// edge anew, it moved by centimetres (metres).
    public static let minimumWidth = 0.5

    /// `after` without `before`, tile by tile (both from one engine, so their pieces
    /// share the tile grid); slivers narrower than `minimumWidth` are left out.
    public static func difference(_ after: DiscoveredAreaSnapshot, minus before: DiscoveredAreaSnapshot,
                                  layer: DiscoveryLayerID) -> DiscoveredAreaSnapshot {
        let region = UUID()
        var result: [TileKey: [DiscoveredPiece]] = [:]
        for (tile, pieces) in after.piecesByTile {
            let old = before.piecesByTile[tile] ?? []
            let oldPolygons = old.map(\.polygon)
            guard Set(pieces.map(\.polygon)) != Set(oldPolygons) else { continue }
            var new = PolygonOps.difference(pieces.map(\.polygon), oldPolygons)
            let half = minimumWidth / 2 / tile.metersPerUnit
            new = PolygonOps.inflate(PolygonOps.inflate(new, by: -half), by: half)
            guard !new.isEmpty else { continue }
            let first = pieces.map(\.lastUpdated).min() ?? Date()
            let last = pieces.map(\.lastUpdated).max() ?? first
            let rect = tile.worldRect
            let scale = tile.metersPerUnit * tile.metersPerUnit
            for polygon in new {
                let inside = rect.contains(polygon.bounds) ? [polygon] : PolygonOps.clip([polygon], to: rect)
                let area = inside.reduce(0) { $0 + $1.area } * scale
                result[tile, default: []].append(DiscoveredPiece(
                    layer: layer, regionID: region, tile: tile, polygon: polygon, areaSquareMeters: area,
                    firstDiscovered: first, lastUpdated: last
                ))
            }
        }
        return DiscoveredAreaSnapshot(layer: layer, piecesByTile: result, maximumMarginUnits: after.maximumMarginUnits)
    }

    /// A cached result, unless its map data changed since.
    private func cached(_ layer: DiscoveryLayerID, model: any DiscoveryModel) async throws -> DiscoveredAreaSnapshot? {
        let pieces = try await store.pieces(layer: layer, tiles: nil)
        guard !pieces.isEmpty else { return nil }
        if model.usesMapData {
            let marks = try await store.dataVersions(layer: layer)
            let current = await model.currentDataVersions(of: Array(marks.keys), fetchingMissing: false)
            guard marks.allSatisfy({ current[$0.key] == nil || current[$0.key] == $0.value }) else { return nil }
        }
        let restored = pieces.map { piece -> DiscoveredPiece in
            var piece = piece
            piece.layer = model.layer
            return piece
        }
        let margin = Int64((2 / WebMercator.metersPerUnit(atLatitude: WebMercator.maxLatitude)).rounded(.up))
        return DiscoveredAreaSnapshot(layer: model.layer, piecesByTile: Dictionary(grouping: restored, by: \.tile), maximumMarginUnits: margin)
    }

    /// Deletes the cached areas of recordings not in `keeping` (`nil`: all of them),
    /// and those of layers not in `layers` (e.g. after parameters changed).
    public func deleteCaches(keeping recordings: Set<UUID>? = nil, layers: Set<DiscoveryLayerID>? = nil) async throws {
        for layer in try await store.layers() {
            let parts = layer.rawValue.components(separatedBy: Self.marker)
            guard parts.count == 2 else { continue }
            let recording = UUID(uuidString: parts[1])
            let keepsRecording = recordings.map { set in recording.map(set.contains) ?? false } ?? false
            let keepsLayer = layers?.contains(DiscoveryLayerID(parts[0])) ?? true
            if !(keepsRecording && keepsLayer) { try await store.removeAllPieces(layer: layer) }
        }
        empty.removeAll()
    }
}
