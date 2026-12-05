import AppIntents
import Foundation
import WidgetKit

@MainActor
public enum MUCallIntentBridge {
    public static var toggleMute: (() -> Bool)?
    public static var toggleDeafen: (() -> Bool)?
}

public struct MUToggleMuteIntent: LiveActivityIntent, AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Toggle Microphone Mute"
    public static let description = IntentDescription("Mutes or unmutes your microphone on the active Mumble server.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        _ = MUCallIntentBridge.toggleMute?()
        ControlCenter.shared.reloadAllControls()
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
        _ = MUCallIntentBridge.toggleDeafen?()
        ControlCenter.shared.reloadAllControls()
        return .result()
    }
}
