import SwiftUI
import WidgetKit

@main
struct NoterWidgets: WidgetBundle {
    init() { AppGroup.shared?.useLanguage() }

    var body: some Widget {
        TodayWidget()
        QuickWidget()
        RecordingWidget()
    }
}

/// The colours and the language of Noter.
extension View {
    func widgetStyle() -> some View {
        foregroundStyle(Color(\.text)).environment(\.locale, Language.current.locale).containerBackground(Color(\.content), for: .widget)
    }
}
