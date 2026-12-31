import ActivityKit
import Foundation
import OSLog

@MainActor
final class WorkoutActivityController {
    static let shared = WorkoutActivityController()

    private let logger = Logger(subsystem: "com.nahinmkhan.FitnessTracker", category: "LiveActivity")
    private var pending: (status: LiveWorkoutStatus, mayStart: Bool)?
    private var worker: Task<Void, Never>?
    private var dismissedWorkouts: Set<UUID> = []
    private var requested: [UUID: Activity<WorkoutActivityAttributes>] = [:]

    func receive(_ status: LiveWorkoutStatus?, mayStart: Bool) {
        guard let status else { return }
        pending = (status, mayStart)
        guard worker == nil else { return }
        worker = Task {
            while let next = pending {
                pending = nil
                await reconcile(next.status, mayStart: next.mayStart)
            }
            worker = nil
        }
    }

    private func reconcile(_ status: LiveWorkoutStatus, mayStart: Bool) async {
        let activities = Activity<WorkoutActivityAttributes>.activities
        let over = status.phase == .ended || status.age() > LiveWorkoutStatus.gone
        for activity in activities where over || activity.attributes.workout != status.workout {
            // Only what the person swiped away should stay away.
            requested[activity.attributes.workout] = nil
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        requested = requested.filter { $0.key == status.workout }
        dismissedWorkouts = dismissedWorkouts.filter { $0 == status.workout }
        guard let phase = WorkoutActivityAttributes.ContentState.Phase(rawValue: status.phase.rawValue),
              status.age() < LiveWorkoutStatus.stale else { return }

        let content = ActivityContent(
            state: WorkoutActivityAttributes.ContentState(
                phase: phase, exercise: status.exercise, reps: status.reps, since: status.since
            ),
            staleDate: status.updated.addingTimeInterval(LiveWorkoutStatus.stale)
        )
        if let activity = activities.first(where: { $0.attributes.workout == status.workout }) {
            requested[status.workout] = activity
            await activity.update(content)
        } else if let activity = requested[status.workout],
                  activity.activityState == .dismissed || activity.activityState == .ended {
            dismissedWorkouts.insert(status.workout)
        } else if mayStart, !dismissedWorkouts.contains(status.workout),
                  requested[status.workout] == nil, ActivityAuthorizationInfo().areActivitiesEnabled {
            // A local ActivityKit request requires the iPhone app to be active.
            do {
                let activity = try Activity.request(attributes: WorkoutActivityAttributes(workout: status.workout),
                                                    content: content, pushType: nil)
                requested[status.workout] = activity
            } catch {
                logger.debug("Live Activity start unavailable: \(error.localizedDescription)")
            }
        }
    }
}
