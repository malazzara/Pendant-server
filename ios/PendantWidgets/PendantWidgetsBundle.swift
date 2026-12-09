import SwiftUI
import WidgetKit

@main
struct PendantWidgetsBundle: WidgetBundle {
    var body: some Widget {
        PendantStatusWidget()
        TalkControl()
        TimerControl()
    }
}
