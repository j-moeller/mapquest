import ActivityKit
import Foundation

/// The recording on the lock screen and in the Dynamic Island while it runs (a Live
/// Activity, drawn by the MapQuestWidgets extension): the time recorded, the distance
/// walked, the area uncovered and the sights found and captured since recording started.
/// `AppModel` feeds it (`refreshRecordingActivity`); the time runs on the lock screen by itself.
@MainActor
final class RecordingActivityController {
    typealias State = RecordingActivityAttributes.ContentState

    /// The figures are worked out at most this often (seconds).
    static let interval: TimeInterval = 15
    /// Unchanged figures are sent again after this long, to keep them from going stale.
    static let refreshInterval: TimeInterval = 5 * 60
    /// Without an update for this long the lock screen says that no positions came.
    static let staleAfter: TimeInterval = 10 * 60

    private var activity: Activity<RecordingActivityAttributes>?
    private var shown: State?
    private var shownAt = Date.distantPast
    private var checkedAt = Date.distantPast

    /// Whether it is time to work out the figures again.
    var isDue: Bool { Date().timeIntervalSince(checkedAt) >= Self.interval }

    /// Shows the figures of the recording that started at `start`: starts the Live Activity
    /// (only in the foreground: `canStart`), takes over one still shown from before the app was
    /// quit, or updates it when they changed.
    func show(start: Date, labels: RecordingActivityAttributes.Labels, state: State, canStart: Bool) {
        checkedAt = Date()
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if let activity, Self.belongs(activity, to: start) {
            guard state != shown || Date().timeIntervalSince(shownAt) >= Self.refreshInterval else { return }
            send(state, to: activity)
            return
        }
        // Still shown from before the app was quit: take it over; end any others.
        let running = Activity<RecordingActivityAttributes>.activities
        if let current = running.first(where: { Self.belongs($0, to: start) }) {
            activity = current
            end(running.filter { $0.id != current.id })
            send(state, to: current)
            return
        }
        guard canStart else { return }
        end(running)
        do {
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleAfter))
            activity = try Activity<RecordingActivityAttributes>.request(attributes: RecordingActivityAttributes(start: start, labels: labels),
                                            content: content, pushType: nil)
            shown = state
            shownAt = Date()
        } catch {
            // Switched off for the app, or too many at once: the recording goes on without it.
            activity = nil
        }
    }

    /// Ends it (and any left over from an earlier recording).
    func end() {
        activity = nil
        shown = nil
        checkedAt = .distantPast
        end(Activity<RecordingActivityAttributes>.activities)
    }

    private func send(_ state: State, to activity: Activity<RecordingActivityAttributes>) {
        shown = state
        shownAt = Date()
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleAfter))
        Task { await activity.update(content) }
    }

    private func end(_ activities: [Activity<RecordingActivityAttributes>]) {
        for activity in activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Whether it shows the recording that started at `start` and is still running.
    private static func belongs(_ activity: Activity<RecordingActivityAttributes>, to start: Date) -> Bool {
        guard activity.activityState == .active || activity.activityState == .stale else { return false }
        return abs(activity.attributes.start.timeIntervalSince(start)) < 1
    }
}
