import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct MUCallControlState: Sendable {
    var isSelfMuted: Bool
    var isSelfDeafened: Bool
}

struct MUCallControlStateProvider: ControlValueProvider {
    var previewValue: MUCallControlState {
        MUCallControlState(isSelfMuted: false, isSelfDeafened: false)
    }

    func currentValue() async throws -> MUCallControlState {
        if let activity = Activity<MUCallActivityAttributes>.activities.first {
            let state = activity.content.state
            return MUCallControlState(
                isSelfMuted: state.isSelfMuted,
                isSelfDeafened: state.isSelfDeafened
            )
        }
        return MUCallControlState(isSelfMuted: false, isSelfDeafened: false)
    }
}

struct MUMuteControlWidget: ControlWidget {
    static let kind = "com.rubycore.mumble.control.mute"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: MUCallControlStateProvider()) { state in
            ControlWidgetButton(action: MUToggleMuteIntent()) {
                Label(
                    NSLocalizedString(state.isSelfMuted ? "Unmute Microphone" : "Mute Microphone", comment: ""),
                    systemImage: state.isSelfMuted ? "mic.slash.fill" : "mic.fill"
                )
            }
            .tint(state.isSelfMuted ? .red : .accentColor)
        }
        .displayName("Mumble Microphone")
        .description("Mute or unmute your Mumble microphone.")
    }
}

struct MUDeafenControlWidget: ControlWidget {
    static let kind = "com.rubycore.mumble.control.deafen"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: MUCallControlStateProvider()) { state in
            ControlWidgetButton(action: MUToggleDeafenIntent()) {
                Label(
                    NSLocalizedString(state.isSelfDeafened ? "Unmute Speaker" : "Mute Speaker", comment: ""),
                    systemImage: state.isSelfDeafened ? "speaker.slash.fill" : "speaker.wave.2.fill"
                )
            }
            .tint(state.isSelfDeafened ? .red : .accentColor)
        }
        .displayName("Mumble Speaker")
        .description("Deafen or undeafen incoming Mumble audio.")
    }
}
