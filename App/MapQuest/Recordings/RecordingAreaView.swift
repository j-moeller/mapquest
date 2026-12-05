import MapQuestCore
import SwiftUI

/// The diff area of a recording: the map with the area it uncovered highlighted.
/// The switch at the top left shows either everything discovered (as it is now)
/// with the new area highlighted, or only the new area. Opens on the recording's way.
struct RecordingAreaView: View {
    let recording: Recording
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var recordings: RecordingLibrary
    @Environment(\.dismiss) private var dismiss
    /// Only the new area, the rest under the fog.
    @AppStorage("RecordingAreaView.onlyNew") private var onlyNew = false
    @State private var newArea: DiscoveredAreaSnapshot?
    @State private var isComputing = false
    @State private var errorText: String?

    var body: some View {
        let layer = model.selectedLayer
        let all = model.state(layer)
        let new = newArea ?? .empty(layer: all.snapshot.layer)
        ZStack(alignment: .top) {
            FogMapView(
                snapshot: onlyNew ? new : all.snapshot,
                identity: "recording:\(recording.id):\(onlyNew ? "new" : "all"):\(newArea == nil ? "pending" : "ready")", // not localized
                version: onlyNew ? 0 : all.version,
                changedTiles: nil,
                cities: model.cities,
                fogStyle: model.debug.fogStyle,
                baseMap: model.debug.baseMap,
                highlight: newArea,
                initialRect: initialRect,
                remembersRegion: false,
                cacheMegabytes: 48
            )
            .ignoresSafeArea()

            VStack(spacing: 8) {
                HStack(alignment: .top) {
                    modeSwitch
                    Spacer(minLength: 8)
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.title3.weight(.semibold))
                            .frame(width: 40, height: 40)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("Close"))
                }
                Spacer()
                // Credit for the base map, as on the main map.
                Text(BaseMapStyle.attribution)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.regularMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, alignment: .trailing)
                figures(layer: layer)
            }
            .padding()
        }
        .task(id: layer) { await compute(layer) }
    }

    /// Old + new (everything, the new area highlighted) or new only.
    private var modeSwitch: some View {
        Picker(tr("Diff area"), selection: $onlyNew) {
            Text(tr("Old + new")).tag(false)
            Text(tr("New only")).tag(true)
        }
        .pickerStyle(.segmented)
        .frame(width: 200)
        .padding(5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private func figures(layer: MapLayer) -> some View {
        // The diff area's own figure once worked out; until then the one kept.
        let key = model.model(for: layer).layer.rawValue
        let uncovered = newArea?.totalAreaSquareMeters ?? recordings[recording.id]?.uncovered[key]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.newArea.opacity(0.35))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.newArea, lineWidth: 2))
                    .frame(width: 16, height: 12)
                Text(tr("Diff area"))
                    .font(.caption.weight(.semibold))
                if layer == .lineOfSight {
                    Text("· " + layer.title) // not localized: punctuation
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(RecordingText.day(recording.start))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline) {
                if let uncovered {
                    Text(Formatters.area(uncovered))
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(Color.newArea)
                } else {
                    ProgressView()
                }
                Text(tr("uncovered"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Text(RecordingText.span(recording) + " · " + Formatters.distance(recording.walkedMeters))
                .font(.footnote)
                .foregroundStyle(.secondary)
            if isComputing {
                Label(tr("Working out the new area…"), systemImage: "hourglass")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else if let newArea, newArea.piecesByTile.isEmpty {
                Text(tr("This recording uncovered nothing new."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }

    /// The recording's way, or where its new area lies.
    private var initialRect: WorldRect? {
        guard let box = recording.bounds else { return nil }
        return WorldRect(bounding: [
            WebMercator.project(GeoCoordinate(latitude: box.minLatitude, longitude: box.minLongitude)),
            WebMercator.project(GeoCoordinate(latitude: box.maxLatitude, longitude: box.maxLongitude)),
        ])
    }

    private func compute(_ layer: MapLayer) async {
        newArea = nil
        errorText = nil
        isComputing = true
        defer { isComputing = false }
        do {
            newArea = try await recordings.newArea(of: recording, model: model.model(for: layer))
        } catch is CancellationError {
        } catch {
            errorText = tr("The new area could not be worked out: {0}", error.localizedDescription)
        }
    }
}

/// How recordings are named in lists and headers.
enum RecordingText {
    /// "Sat, 5 Dec 2026".
    static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).weekday(.abbreviated).locale(Formatters.locale))
    }

    /// "14:05–15:17 · 1 h 12 min".
    static func span(_ recording: Recording) -> String {
        let style = Date.FormatStyle(date: .omitted, time: .shortened).locale(Formatters.locale)
        return recording.start.formatted(style) + "–" + recording.end.formatted(style) + " · " + Formatters.duration(recording.duration)
    }
}
