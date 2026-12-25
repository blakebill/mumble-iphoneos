import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }

@main
struct MumbleWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MUCallLiveActivityWidget()
        MUMuteControlWidget()
        MUDeafenControlWidget()
    }
}

struct MUCallControlState: Sendable {
    var isSelfMuted = false
    var isSelfDeafened = false
}

struct MUCallControlStateProvider: ControlValueProvider {
    var previewValue: MUCallControlState { MUCallControlState() }
    func currentValue() async throws -> MUCallControlState {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let s = Activity<MUCallActivityAttributes>.activities.first?.content.state
                continuation.resume(returning: MUCallControlState(isSelfMuted: s?.isSelfMuted ?? false, isSelfDeafened: s?.isSelfDeafened ?? false))
            }
        }
    }
}

private func controlBody<I: AppIntent>(
    kind: String,
    name: LocalizedStringResource,
    desc: LocalizedStringResource,
    intent: I,
    isOn: @escaping @Sendable (MUCallControlState) -> Bool,
    onTitle: String,
    offTitle: String,
    onImg: String,
    offImg: String
) -> some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: kind, provider: MUCallControlStateProvider()) { s in
        ControlWidgetButton(action: intent) {
            Label(isOn(s) ? onTitle : offTitle, systemImage: isOn(s) ? onImg : offImg)
        }
        .tint(isOn(s) ? .red : .accentColor)
    }
    .displayName(name)
    .description(desc)
}

struct MUMuteControlWidget: ControlWidget {
    static let kind = "com.rubycore.mumble.control.mute"
    var body: some ControlWidgetConfiguration {
        controlBody(
            kind: Self.kind,
            name: "Mumble Microphone",
            desc: "Mute or unmute your Mumble microphone.",
            intent: MUToggleMuteIntent(),
            isOn: { $0.isSelfMuted },
            onTitle: L("Unmute Microphone"),
            offTitle: L("Mute Microphone"),
            onImg: "mic.slash.fill",
            offImg: "mic.fill"
        )
    }
}

struct MUDeafenControlWidget: ControlWidget {
    static let kind = "com.rubycore.mumble.control.deafen"
    var body: some ControlWidgetConfiguration {
        controlBody(
            kind: Self.kind,
            name: "Mumble Speaker",
            desc: "Deafen or undeafen incoming Mumble audio.",
            intent: MUToggleDeafenIntent(),
            isOn: { $0.isSelfDeafened },
            onTitle: L("Unmute Speaker"),
            offTitle: L("Mute Speaker"),
            onImg: "speaker.slash.fill",
            offImg: "speaker.wave.2.fill"
        )
    }
}

struct MUCallLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MUCallActivityAttributes.self) { context in
            lockScreenView(context: context)
                .activityBackgroundTint(.black.opacity(0.82))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state, st = status(for: s)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.serverName).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                        Label(s.channelName, systemImage: "speaker.wave.2.fill").font(.subheadline.weight(.semibold)).lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Image(systemName: st.symbol).font(.subheadline.weight(.semibold)).foregroundStyle(st.color)
                        Text(participantLabel(s.participantCount)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 10) {
                        Text(st.title).font(.footnote.weight(.medium)).foregroundStyle(st.color).lineLimit(1)
                        Spacer(minLength: 8)
                        controlButtons(s, size: 36, tint: .secondary.opacity(0.35), bold: false)
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: st.symbol).foregroundStyle(st.color)
            } compactTrailing: {
                Text(compactTrailingText(s))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(s.activeSpeaker != nil && !s.isSelfDeafened ? .green : .primary)
                    .lineLimit(1)
            } minimal: {
                Image(systemName: st.symbol).foregroundStyle(st.color)
            }
        }
    }

    @ViewBuilder
    private func lockScreenView(context: ActivityViewContext<MUCallActivityAttributes>) -> some View {
        let s = context.state, st = status(for: s)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "speaker.wave.2.fill").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text("\(context.attributes.serverName) · \(s.channelName)").font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Image(systemName: st.symbol).font(.caption.weight(.semibold)).foregroundStyle(st.color)
                    Text(st.title).font(.caption.weight(.medium)).foregroundStyle(st.color).lineLimit(1)
                    Text("· \(participantLabel(s.participantCount))").font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) { controlButtons(s, size: 40, tint: .white.opacity(0.18), bold: true) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private func controlButtons(_ s: MUCallActivityAttributes.ContentState, size: CGFloat, tint: Color, bold: Bool) -> some View {
        controlButton(MUToggleMuteIntent(), active: s.isSelfMuted, on: L("Unmute Microphone"), off: L("Mute Microphone"), onImg: "mic.slash.fill", offImg: "mic.fill", size: size, tint: tint, bold: bold)
        controlButton(MUToggleDeafenIntent(), active: s.isSelfDeafened, on: L("Unmute Speaker"), off: L("Mute Speaker"), onImg: "speaker.slash.fill", offImg: "speaker.wave.2.fill", size: size, tint: tint, bold: bold)
    }

    private func controlButton<I: AppIntent>(_ intent: I, active: Bool, on: String, off: String, onImg: String, offImg: String, size: CGFloat, tint: Color, bold: Bool) -> some View {
        let title = active ? on : off
        return Button(intent: intent) {
            Label(title, systemImage: active ? onImg : offImg)
                .labelStyle(.iconOnly)
                .font(bold ? Font.body.weight(.semibold) : nil)
                .frame(width: size, height: size)
        }
        .buttonStyle(.borderedProminent)
        .tint(active ? .red : tint)
        .accessibilityLabel(title)
    }

    private func status(for s: MUCallActivityAttributes.ContentState) -> (symbol: String, color: Color, title: String) {
        if s.isReconnecting { return ("arrow.triangle.2.circlepath", .orange, L("Reconnect")) }
        if s.isSelfDeafened { return ("speaker.slash.fill", .red, L("Audio off")) }
        if let speaker = s.activeSpeaker, !speaker.isEmpty { return ("waveform", .green, speaker) }
        if s.isSelfMuted { return ("mic.slash.fill", .red, L("Microphone muted")) }
        return ("headphones", .cyan, L("Listening"))
    }

    private func compactTrailingText(_ s: MUCallActivityAttributes.ContentState) -> String {
        s.isReconnecting ? "…" : (s.activeSpeaker.flatMap { !$0.isEmpty && !s.isSelfDeafened ? $0 : nil } ?? s.channelName)
    }

    private func participantLabel(_ count: Int) -> String {
        count == 1 ? L("1 member") : String(format: L("%lu members"), UInt(max(0, count)))
    }
}
