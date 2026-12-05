import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private func localizedString(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

struct MUCallLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MUCallActivityAttributes.self) { context in
            lockScreenView(context: context)
                .activityBackgroundTint(.black.opacity(0.82))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.serverName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Label(context.state.channelName, systemImage: "speaker.wave.2.fill")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        statusBadge(state: context.state)
                        Text(participantLabel(count: context.state.participantCount))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(statusTitle(state: context.state))
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(statusColor(state: context.state))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button(intent: MUToggleMuteIntent()) {
                            Label(
                                context.state.isSelfMuted ? localizedString("Unmute Microphone") : localizedString("Mute Microphone"),
                                systemImage: context.state.isSelfMuted ? "mic.slash.fill" : "mic.fill"
                            )
                            .labelStyle(.iconOnly)
                            .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(context.state.isSelfMuted ? .red : .secondary.opacity(0.35))

                        Button(intent: MUToggleDeafenIntent()) {
                            Label(
                                context.state.isSelfDeafened ? localizedString("Unmute Speaker") : localizedString("Mute Speaker"),
                                systemImage: context.state.isSelfDeafened ? "speaker.slash.fill" : "speaker.wave.2.fill"
                            )
                            .labelStyle(.iconOnly)
                            .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(context.state.isSelfDeafened ? .red : .secondary.opacity(0.35))
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: statusSymbol(state: context.state))
                    .foregroundStyle(statusColor(state: context.state))
            } compactTrailing: {
                Text(compactTrailingText(state: context.state))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(context.state.activeSpeaker != nil && !context.state.isSelfDeafened ? .green : .primary)
                    .lineLimit(1)
            } minimal: {
                Image(systemName: statusSymbol(state: context.state))
                    .foregroundStyle(statusColor(state: context.state))
            }
        }
    }

    @ViewBuilder
    private func lockScreenView(context: ActivityViewContext<MUCallActivityAttributes>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("\(context.attributes.serverName) · \(context.state.channelName)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Image(systemName: statusSymbol(state: context.state))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(statusColor(state: context.state))
                    Text(statusTitle(state: context.state))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(statusColor(state: context.state))
                        .lineLimit(1)
                    Text("· \(participantLabel(count: context.state.participantCount))")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button(intent: MUToggleMuteIntent()) {
                    Image(systemName: context.state.isSelfMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.borderedProminent)
                .tint(context.state.isSelfMuted ? .red : .white.opacity(0.18))
                .accessibilityLabel(context.state.isSelfMuted ? localizedString("Unmute Microphone") : localizedString("Mute Microphone"))

                Button(intent: MUToggleDeafenIntent()) {
                    Image(systemName: context.state.isSelfDeafened ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.borderedProminent)
                .tint(context.state.isSelfDeafened ? .red : .white.opacity(0.18))
                .accessibilityLabel(context.state.isSelfDeafened ? localizedString("Unmute Speaker") : localizedString("Mute Speaker"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private func statusBadge(state: MUCallActivityAttributes.ContentState) -> some View {
        Image(systemName: statusSymbol(state: state))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(statusColor(state: state))
    }

    private func statusSymbol(state: MUCallActivityAttributes.ContentState) -> String {
        if state.isReconnecting { return "arrow.triangle.2.circlepath" }
        if state.isSelfDeafened { return "speaker.slash.fill" }
        if let speaker = state.activeSpeaker, !speaker.isEmpty { return "waveform" }
        if state.isSelfMuted { return "mic.slash.fill" }
        return "headphones"
    }

    private func statusColor(state: MUCallActivityAttributes.ContentState) -> Color {
        if state.isReconnecting { return .orange }
        if state.isSelfDeafened { return .red }
        if let speaker = state.activeSpeaker, !speaker.isEmpty { return .green }
        if state.isSelfMuted { return .red }
        return .cyan
    }

    private func statusTitle(state: MUCallActivityAttributes.ContentState) -> String {
        if state.isReconnecting { return localizedString("Reconnect") }
        if let speaker = state.activeSpeaker, !speaker.isEmpty, !state.isSelfDeafened {
            return speaker
        }
        if state.isSelfDeafened { return localizedString("Audio off") }
        if state.isSelfMuted { return localizedString("Microphone muted") }
        return localizedString("Listening")
    }

    private func compactTrailingText(state: MUCallActivityAttributes.ContentState) -> String {
        if state.isReconnecting { return "…" }
        if let speaker = state.activeSpeaker, !speaker.isEmpty, !state.isSelfDeafened {
            return speaker
        }
        return state.channelName
    }

    private func participantLabel(count: Int) -> String {
        if count == 1 {
            return localizedString("1 member")
        }
        return String(format: localizedString("%lu members"), UInt(max(0, count)))
    }
}
