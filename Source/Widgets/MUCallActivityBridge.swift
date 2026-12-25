import ActivityKit
import AppIntents
import Foundation
import WidgetKit

// Minimal Swift bridge required for iOS ActivityKit, AppIntents, and WidgetKit.
// Debouncing, state deduplication, and call orchestration live in Objective-C (MUConnectionController.m).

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

@MainActor
public enum MUCallIntentBridge {
    public static var toggleMute: (() -> Bool)?
    public static var toggleDeafen: (() -> Bool)?

    fileprivate static func perform(_ action: (() -> Bool)?) {
        _ = action?()
        ControlCenter.shared.reloadAllControls()
    }
}

public struct MUToggleMuteIntent: LiveActivityIntent, AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Toggle Microphone Mute"
    public static let description = IntentDescription("Mutes or unmutes your microphone on the active Mumble server.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        MUCallIntentBridge.perform(MUCallIntentBridge.toggleMute)
        return .result()
    }
}

public struct MUToggleDeafenIntent: LiveActivityIntent, AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Toggle Speaker Deafen"
    public static let description = IntentDescription("Mutes or unmutes incoming server audio and your microphone.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        MUCallIntentBridge.perform(MUCallIntentBridge.toggleDeafen)
        return .result()
    }
}

@MainActor
@objc(MUCallActivityController)
@objcMembers
public final class MUCallActivityController: NSObject {
    public static let shared = MUCallActivityController()

    private var activity: Activity<MUCallActivityAttributes>?
    private var lastState: MUCallActivityAttributes.ContentState?
    private var updateSequence: UInt64 = 0

    private override init() { super.init() }

    public func registerToggleMuteHandler(_ handler: @escaping () -> Bool) {
        MUCallIntentBridge.toggleMute = handler
    }

    public func registerToggleDeafenHandler(_ handler: @escaping () -> Bool) {
        MUCallIntentBridge.toggleDeafen = handler
    }

    private static func reloadControls() {
        ControlCenter.shared.reloadAllControls()
    }

    public func cleanupStaleActivities() {
        let stale = Activity<MUCallActivityAttributes>.activities
        guard !stale.isEmpty else { return }
        Task { @MainActor in
            for item in stale { await item.end(nil, dismissalPolicy: .immediate) }
            Self.reloadControls()
        }
    }

    public func start(
        serverName: String,
        userName: String,
        channelName: String,
        muted: Bool,
        deafened: Bool,
        participantCount: Int
    ) {
        let state = MUCallActivityAttributes.ContentState(
            channelName: channelName,
            isSelfMuted: muted,
            isSelfDeafened: deafened,
            participantCount: participantCount
        )
        lastState = state
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            Self.reloadControls()
            return
        }
        let previous = activity
        activity = nil
        let attrs = MUCallActivityAttributes(serverName: serverName, userName: userName)
        do {
            if let previous {
                Task { @MainActor in await previous.end(nil, dismissalPolicy: .immediate) }
            }
            activity = try Activity.request(
                attributes: attrs,
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
        } catch {
            NSLog("Failed to start Live Activity: %@", error.localizedDescription)
        }
        Self.reloadControls()
    }

    public func update(
        channelName: String,
        activeSpeaker: String?,
        muted: Bool,
        deafened: Bool,
        reconnecting: Bool,
        participantCount: Int
    ) {
        let next = MUCallActivityAttributes.ContentState(
            channelName: channelName,
            activeSpeaker: activeSpeaker,
            isSelfMuted: muted,
            isSelfDeafened: deafened,
            isReconnecting: reconnecting,
            participantCount: participantCount
        )
        let reloadControls = (lastState?.isSelfMuted != next.isSelfMuted) || (lastState?.isSelfDeafened != next.isSelfDeafened)
        lastState = next
        updateSequence &+= 1
        let sequence = updateSequence
        if let current = activity {
            let content = ActivityContent(state: next, staleDate: nil)
            Task { @MainActor [weak self] in
                guard let self, self.updateSequence == sequence, self.activity?.id == current.id else { return }
                await current.update(content)
            }
        }
        if reloadControls { Self.reloadControls() }
    }

    public func end() {
        let hadState = (lastState != nil) || (activity != nil)
        lastState = nil
        let current = activity
        activity = nil
        let leftover = Activity<MUCallActivityAttributes>.activities
        guard current != nil || !leftover.isEmpty || hadState else { return }
        Task { @MainActor in
            if let current { await current.end(nil, dismissalPolicy: .immediate) }
            for item in leftover where item.id != current?.id {
                await item.end(nil, dismissalPolicy: .immediate)
            }
            Self.reloadControls()
        }
    }
}
