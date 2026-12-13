import ActivityKit
import Foundation

struct SigningActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var progress: Double
        var phase: String
        var finished: Bool
        var failed: Bool
    }
    let jobID: UUID
    let appName: String
}
