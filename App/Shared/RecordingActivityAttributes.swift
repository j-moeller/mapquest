import ActivityKit
import Foundation

/// A recording on the lock screen and in the Dynamic Island while it runs (a Live
/// Activity). Shared by the app, which starts, updates and ends it
/// (`RecordingActivityController`), and the widget extension, which draws it
/// (`RecordingLiveActivity`).
///
/// The app writes every text in its own language (the extension does not know the
/// language chosen in the app); the time recorded runs on the lock screen by itself.
struct RecordingActivityAttributes: ActivityAttributes {
    /// What changes while recording, formatted by the app.
    struct ContentState: Codable, Hashable {
        /// The distance walked since recording started ("2.4 km").
        var walked: String
        /// The area uncovered since then, in the layer shown on the map ("0.12 km²").
        var uncovered: String
        /// Sights discovered since then.
        var sightsFound: Int
        /// Sights captured (first photographed) since then.
        var sightsCaptured: Int
    }

    /// The labels, in the app's language.
    struct Labels: Codable, Hashable {
        var title: String
        var walked: String
        var uncovered: String
        var found: String
        var captured: String
        /// Shown when no update came for a while (no new positions, or the app was closed).
        var stale: String
    }

    /// When recording started.
    var start: Date
    var labels: Labels
}
