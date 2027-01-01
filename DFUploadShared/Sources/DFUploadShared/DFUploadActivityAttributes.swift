import ActivityKit
import Foundation

public struct DFUploadActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var progress: Double
        public var uploadedCount: Int
        public var totalCount: Int
        public var isComplete: Bool

        public init(
            progress: Double,
            uploadedCount: Int,
            totalCount: Int,
            isComplete: Bool
        ) {
            self.progress = progress
            self.uploadedCount = uploadedCount
            self.totalCount = totalCount
            self.isComplete = isComplete
        }
    }

    public var serverHost: String?

    public init(serverHost: String?) {
        self.serverHost = serverHost
    }
}
