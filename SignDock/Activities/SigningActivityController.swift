import ActivityKit
import Foundation

@MainActor
final class SigningActivityController {
    private var activity: Activity<SigningActivity>?
    private var lastUpdate = Date.distantPast

    func start(name: String, jobID: UUID) {
        guard UserDefaults.standard.object(forKey: "liveSigningProgress") as? Bool ?? true,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = SigningActivity.ContentState(progress: 0, phase: "准备签名", finished: false, failed: false)
        activity = try? Activity.request(attributes: SigningActivity(jobID: jobID, appName: name),
                                        content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(120)), pushType: nil)
    }

    func update(fraction: Double, message: String) async {
        guard let activity, Date().timeIntervalSince(lastUpdate) >= 0.75 else { return }
        lastUpdate = Date()
        await activity.update(ActivityContent(state: .init(progress: min(1, max(0, fraction)), phase: message,
                                                          finished: false, failed: false), staleDate: Date().addingTimeInterval(120)))
    }

    func end(message: String, failed: Bool) async {
        guard let activity else { return }
        self.activity = nil
        await activity.end(ActivityContent(state: .init(progress: failed ? 0 : 1, phase: message,
                                                       finished: true, failed: failed), staleDate: nil),
                           dismissalPolicy: .after(Date().addingTimeInterval(60)))
    }

    static func endInterruptedActivities() async {
        for item in Activity<SigningActivity>.activities {
            await item.end(ActivityContent(state: .init(progress: 0, phase: "上次任务已中断", finished: true, failed: true),
                                           staleDate: nil), dismissalPolicy: .immediate)
        }
    }
}
