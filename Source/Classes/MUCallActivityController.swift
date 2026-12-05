import ActivityKit
import Foundation
import WidgetKit

@MainActor
@objc(MUCallActivityController)
@objcMembers
public final class MUCallActivityController: NSObject {
    public static let shared = MUCallActivityController()

    private var activity: Activity<MUCallActivityAttributes>?
    private var lastSentState: MUCallActivityAttributes.ContentState?
    private var pendingSpeakerWork: DispatchWorkItem?
    private var pendingSpeakerState: MUCallActivityAttributes.ContentState?
    private var latestUpdateSequence: UInt64 = 0

    private override init() {
        super.init()
    }

    public func registerToggleMuteHandler(_ handler: @escaping () -> Bool) {
        MUCallIntentBridge.toggleMute = handler
    }

    public func registerToggleDeafenHandler(_ handler: @escaping () -> Bool) {
        MUCallIntentBridge.toggleDeafen = handler
    }

    public func cleanupStaleActivities() {
        let stale = Activity<MUCallActivityAttributes>.activities
        guard !stale.isEmpty else { return }
        Task {
            for item in stale {
                await item.end(nil, dismissalPolicy: .immediate)
            }
            ControlCenter.shared.reloadAllControls()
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
        pendingSpeakerWork?.cancel()
        pendingSpeakerWork = nil
        pendingSpeakerState = nil

        let trimmedServer = serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedServer = trimmedServer.isEmpty ? "Mumble" : trimmedServer
        let resolvedUser = userName.isEmpty ? "Mumble" : userName
        let resolvedChannel = channelName.isEmpty ? "Root" : channelName
        let count = max(1, participantCount)

        let state = MUCallActivityAttributes.ContentState(
            channelName: resolvedChannel,
            activeSpeaker: nil,
            isSelfMuted: muted,
            isSelfDeafened: deafened,
            isReconnecting: false,
            participantCount: count
        )

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            lastSentState = state
            ControlCenter.shared.reloadAllControls()
            return
        }

        let previous = activity
        activity = nil
        lastSentState = state

        let attributes = MUCallActivityAttributes(serverName: resolvedServer, userName: resolvedUser)
        let content = ActivityContent(state: state, staleDate: nil)
        do {
            if let previous {
                Task { await previous.end(nil, dismissalPolicy: .immediate) }
            }
            activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
        } catch {
            NSLog("Failed to start Live Activity: %@", error.localizedDescription)
        }
        ControlCenter.shared.reloadAllControls()
    }

    public func update(
        channelName: String,
        activeSpeaker: String?,
        muted: Bool,
        deafened: Bool,
        reconnecting: Bool,
        participantCount: Int
    ) {
        let resolvedChannel = channelName.isEmpty ? "Root" : channelName
        let cleanSpeaker = (activeSpeaker?.isEmpty == false) ? activeSpeaker : nil
        let next = MUCallActivityAttributes.ContentState(
            channelName: resolvedChannel,
            activeSpeaker: cleanSpeaker,
            isSelfMuted: muted,
            isSelfDeafened: deafened,
            isReconnecting: reconnecting,
            participantCount: max(1, participantCount)
        )

        if next == lastSentState {
            pendingSpeakerWork?.cancel()
            pendingSpeakerWork = nil
            pendingSpeakerState = nil
            return
        }

        let controlOrChannelChanged: Bool
        if let last = lastSentState {
            controlOrChannelChanged =
                last.isSelfMuted != next.isSelfMuted ||
                last.isSelfDeafened != next.isSelfDeafened ||
                last.isReconnecting != next.isReconnecting ||
                last.channelName != next.channelName ||
                last.participantCount != next.participantCount
        } else {
            controlOrChannelChanged = true
        }

        if controlOrChannelChanged {
            pendingSpeakerWork?.cancel()
            pendingSpeakerWork = nil
            pendingSpeakerState = nil
            push(state: next, reloadControls: (lastSentState?.isSelfMuted != next.isSelfMuted) || (lastSentState?.isSelfDeafened != next.isSelfDeafened))
            return
        }

        pendingSpeakerState = next
        if pendingSpeakerWork == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingSpeakerWork = nil
                guard let state = self.pendingSpeakerState else { return }
                self.pendingSpeakerState = nil
                if state != self.lastSentState {
                    self.push(state: state, reloadControls: false)
                }
            }
            pendingSpeakerWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
        }
    }

    public func end() {
        pendingSpeakerWork?.cancel()
        pendingSpeakerWork = nil
        pendingSpeakerState = nil
        lastSentState = nil
        let current = activity
        activity = nil
        let leftover = Activity<MUCallActivityAttributes>.activities
        Task {
            if let current {
                await current.end(nil, dismissalPolicy: .immediate)
            }
            for item in leftover where item.id != current?.id {
                await item.end(nil, dismissalPolicy: .immediate)
            }
            ControlCenter.shared.reloadAllControls()
        }
    }

    private func push(state: MUCallActivityAttributes.ContentState, reloadControls: Bool) {
        lastSentState = state
        latestUpdateSequence &+= 1
        let sequence = latestUpdateSequence
        if let current = activity {
            let content = ActivityContent(state: state, staleDate: nil)
            Task { @MainActor [weak self] in
                guard let self, self.latestUpdateSequence == sequence, self.activity?.id == current.id else { return }
                await current.update(content)
            }
        }
        if reloadControls {
            ControlCenter.shared.reloadAllControls()
        }
    }
}
