import SwiftUI
import WidgetKit

@main
struct MumbleWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MUCallLiveActivityWidget()
        MUMuteControlWidget()
        MUDeafenControlWidget()
    }
}
