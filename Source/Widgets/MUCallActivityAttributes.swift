import ActivityKit
import Foundation

public struct MUCallActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var channelName: String
        public var activeSpeaker: String?
        public var isSelfMuted: Bool
        public var isSelfDeafened: Bool
        public var isReconnecting: Bool
        public var participantCount: Int

        public init(
            channelName: String,
            activeSpeaker: String? = nil,
            isSelfMuted: Bool = false,
            isSelfDeafened: Bool = false,
            isReconnecting: Bool = false,
            participantCount: Int = 1
        ) {
            self.channelName = channelName
            self.activeSpeaker = activeSpeaker
            self.isSelfMuted = isSelfMuted
            self.isSelfDeafened = isSelfDeafened
            self.isReconnecting = isReconnecting
            self.participantCount = participantCount
        }
    }

    public var serverName: String
    public var userName: String

    public init(serverName: String, userName: String) {
        self.serverName = serverName
        self.userName = userName
    }
}
