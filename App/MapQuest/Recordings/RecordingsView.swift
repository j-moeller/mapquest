import MapQuestCore
import SwiftUI

/// Menu › Recordings: every recording, newest first, by month, with its figures.
/// Each opens what happened in it and its diff area on the map.
struct RecordingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var recordings: RecordingLibrary
    @EnvironmentObject private var captures: CaptureModel

    var body: some View {
        let key = model.model(for: model.selectedLayer).layer.rawValue
        List {
            if recordings.isRecovering {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(tr("Looking for recordings in the track…"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if recordings.recordings.isEmpty && !recordings.isRecovering {
                ContentUnavailableView {
                    Label(tr("No recordings yet"), systemImage: "record.circle")
                } description: {
                    Text(tr("Start recording with the button at the bottom of the map. When you stop, the recording is kept here with what it brought."))
                }
            }
            ForEach(months) { month in
                Section {
                    ForEach(month.recordings) { recording in
                        NavigationLink {
                            RecordingDetailView(recordingID: recording.id)
                        } label: {
                            RecordingRow(recording: recording, areaKey: key)
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets { recordings.remove(month.recordings[index].id) }
                    }
                } header: {
                    Text(month.title)
                }
            }
            if !recordings.recordings.isEmpty || recordings.log.hasRecovered {
                Section {
                    Button {
                        model.recoverRecordings(again: true)
                    } label: {
                        Label(tr("Look for recordings in the track again"), systemImage: "arrow.clockwise")
                    }
                    .disabled(recordings.isRecovering)
                } footer: {
                    Text(tr("Recordings from before they were kept are recovered from the track: a long pause, or a short one with a jump in place, ends one. Their start and end are approximate. Removing a recording keeps its positions and discoveries."))
                }
            }
        }
        .navigationTitle(tr("Recordings"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            model.attributeRecordings(captures)
            // Areas not worked out yet, newest first, while the list is open.
            await recordings.measureMissing(model: model.model(for: model.selectedLayer))
        }
    }

    private struct Month: Identifiable {
        let id: String
        let title: String
        let recordings: [Recording]
    }

    /// The recordings by month, newest first.
    private var months: [Month] {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Formatters.locale
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        let groups = Dictionary(grouping: recordings.recordings.reversed()) {
            calendar.dateInterval(of: .month, for: $0.start)?.start ?? $0.start
        }
        return groups.keys.sorted(by: >).map { start in
            Month(id: "\(start.timeIntervalSince1970)", title: formatter.string(from: start), recordings: groups[start] ?? [])
        }
    }
}

/// A recording in the list: when, how long, how far, how much uncovered, and sights and photos.
struct RecordingRow: View {
    let recording: Recording
    /// The layer whose area is shown (`DiscoveryLayerID`).
    let areaKey: String
    @EnvironmentObject private var captures: CaptureModel

    var body: some View {
        let counts = RecordingCounts(recording, catalog: captures.catalog)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(RecordingText.day(recording.start))
                    .font(.subheadline.weight(.semibold))
                if recording.isRecovered {
                    Text(tr("Recovered"))
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }
            Text(RecordingText.span(recording))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Label(Formatters.distance(recording.walkedMeters), systemImage: "figure.walk")
                if let area = recording.uncovered[areaKey] {
                    Label(Formatters.area(area), systemImage: "square.dashed.inset.filled")
                        .foregroundStyle(area > 0 ? Color.newArea : .secondary)
                }
                if counts.found > 0 {
                    Label(Formatters.number(counts.found), systemImage: "binoculars.fill")
                }
                if counts.captured > 0 {
                    Label(Formatters.number(counts.captured), systemImage: "camera.fill")
                }
                if counts.photos > 0 {
                    Label(Formatters.number(counts.photos), systemImage: "photo")
                }
            }
            .font(.caption)
            .labelStyle(CompactLabelStyle())
        }
        .padding(.vertical, 2)
    }
}

/// Icon and value close together.
private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            configuration.title
        }
    }
}

/// The figures of what happened in a recording.
struct RecordingCounts {
    /// Sights discovered (places of remembrance aside), captured, photos, stations, achievements.
    var found = 0, captured = 0, photos = 0, stations = 0, achievements = 0, remembered = 0

    init(_ recording: Recording, catalog: SightCatalog) {
        for event in recording.events {
            switch event.kind {
            case .discovered:
                if catalog[event.id]?.isPlaceOfRemembrance ?? false { remembered += 1 } else { found += 1 }
            case .captured: captured += 1
            case .photo: photos += 1
            case .station: stations += 1
            case .achievement: achievements += 1
            case .nearby: break
            }
        }
    }
}

/// One recording: its figures, the diff area on the map, its photos and
/// everything that happened in it, in order.
struct RecordingDetailView: View {
    let recordingID: UUID
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var recordings: RecordingLibrary
    @EnvironmentObject private var captures: CaptureModel
    @Environment(\.dismiss) private var dismiss
    @State private var showsArea = false
    @State private var confirmRemove = false
    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 2)]

    var body: some View {
        Group {
            if let recording = recordings[recordingID] {
                content(recording)
            } else {
                ContentUnavailableView(tr("Recording removed"), systemImage: "record.circle")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func content(_ recording: Recording) -> some View {
        let layer = model.selectedLayer
        let key = model.model(for: layer).layer.rawValue
        let counts = RecordingCounts(recording, catalog: captures.catalog)
        let photos = recording.events(.photo).compactMap { event in captures.log.album.first { $0.fileName == event.fileName } }
        return List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(RecordingText.day(recording.start))
                        .font(.title3.bold())
                    Text(RecordingText.span(recording))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if recording.isRecovered {
                        Text(tr("Recovered from the track afterwards: start and end are approximate."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button {
                    showsArea = true
                } label: {
                    Label(tr("Diff area"), systemImage: "square.2.layers.3d.top.filled")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.newArea)
                .listRowSeparator(.hidden)
                .accessibilityHint(tr("Shows the map with the area this recording uncovered highlighted"))
            }

            Section {
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        figure(Formatters.distance(recording.walkedMeters), tr("Walked"), symbol: "figure.walk", tint: .green)
                        figure(recording.uncovered[key].map(Formatters.area) ?? "…", tr("Area uncovered"),
                               symbol: "square.dashed.inset.filled", tint: .newArea)
                    }
                    GridRow {
                        figure(Formatters.number(counts.found), tr("Sights found"), symbol: "binoculars.fill", tint: .orange)
                        figure(Formatters.number(counts.captured), tr("Sights captured"), symbol: "camera.fill", tint: .captureGold)
                    }
                    if counts.stations > 0 || counts.achievements > 0 {
                        GridRow {
                            figure(Formatters.number(counts.stations), tr("Stations"), symbol: "tram.fill", tint: .blue)
                            figure(Formatters.number(counts.achievements), tr("Achievements"), symbol: "trophy.fill", tint: .purple)
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
            }

            if !photos.isEmpty {
                Section {
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(photos) { photo in
                            NavigationLink {
                                TakenPhotoDetail(photo: photo)
                            } label: {
                                TakenPhotoImage(photo: photo)
                                    .aspectRatio(1, contentMode: .fit)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(tr("Your photo of {0}", captures.catalog[photo.sightID]?.name ?? photo.sightID))
                        }
                    }
                    .listRowInsets(EdgeInsets())
                } header: {
                    Text(trn("{0} photo", "{0} photos", photos.count))
                }
            }

            Section {
                if recording.events.isEmpty {
                    Text(tr("No sights, photos or stations in this recording."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(recording.events.enumerated()), id: \.offset) { _, event in
                    eventRow(event)
                }
            } header: {
                Text(tr("What happened"))
            }

            Section {
                Button(tr("Remove this recording"), role: .destructive) {
                    confirmRemove = true
                }
            } footer: {
                Text(tr("Only the recording is removed; its positions and discoveries stay."))
            }
        }
        .task(id: key) {
            model.attributeRecordings(captures)
            if recording.uncovered[key] == nil {
                _ = try? await recordings.newArea(of: recording, model: model.model(for: layer))
            }
        }
        .fullScreenCover(isPresented: $showsArea) {
            RecordingAreaView(recording: recording)
                .environmentObject(model)
                .environmentObject(recordings)
        }
        .confirmationDialog(tr("Remove this recording?"), isPresented: $confirmRemove, titleVisibility: .visible) {
            Button(tr("Remove"), role: .destructive) {
                recordings.remove(recording.id)
                dismiss()
            }
        } message: {
            Text(tr("Only the recording is removed; its positions and discoveries stay."))
        }
    }

    private func figure(_ value: String, _ label: String, symbol: String, tint: Color) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(tint)
            Text(value)
                .font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    /// "14:12  Berliner Dom discovered", with the sight's badge; sights open their entry.
    @ViewBuilder
    private func eventRow(_ event: RecordingEvent) -> some View {
        let time = event.date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(Formatters.locale))
        let sight = captures.catalog[event.id]
        switch event.kind {
        case .nearby, .discovered, .captured, .photo:
            if let sight {
                NavigationLink {
                    SightEntryView(sight: sight)
                } label: {
                    HStack(spacing: 10) {
                        SightBadge(category: sight.category, captured: event.kind == .captured, size: 30)
                        eventText(time, Self.sightText(event.kind, name: sight.name, remembrance: sight.isPlaceOfRemembrance))
                    }
                }
            } else {
                eventLine(time, Self.sightText(event.kind, name: event.id, remembrance: false), symbol: "mappin")
            }
        case .station:
            eventLine(time, tr("{0} collected", captures.stations[event.id]?.names.primary() ?? event.id), symbol: "tram.fill")
        case .achievement:
            let title = captures.achievements.entries.first { $0.achievement.id == event.id }?.achievement.title ?? event.id
            eventLine(time, tr("Achievement: {0}", title), symbol: "trophy.fill")
        }
    }

    private static func sightText(_ kind: RecordingEvent.Kind, name: String, remembrance: Bool) -> String {
        switch kind {
        case .nearby: return tr("Came near {0}", name)
        case .discovered: return remembrance ? tr("Visited {0}, a place of remembrance", name) : tr("{0} discovered", name)
        case .captured: return tr("{0} captured", name)
        case .photo: return tr("Your photo of {0}", name)
        case .station, .achievement: return name
        }
    }

    private func eventLine(_ time: String, _ text: String, symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 30)
            eventText(time, text)
        }
    }

    private func eventText(_ time: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(time)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Text(text)
                .font(.subheadline)
        }
    }
}
