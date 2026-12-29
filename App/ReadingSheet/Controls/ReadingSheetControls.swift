import AppIntents
import SwiftUI
import WidgetKit

/// コントロールセンターとロック画面に置くボタン（§5.5 (e)、S14）。
@main struct ReadingSheetControls: WidgetBundle {
    var body: some Widget {
        PickControl()
        AskControl()
    }
}

struct PickControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "pick") {
            ControlWidgetButton(action: PickIntent()) { Label("拾う", systemImage: "tray.and.arrow.down") }
        }
        .displayName("拾う")
        .description("いま聞いている文を拾います")
    }
}

struct AskControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "ask") {
            ControlWidgetButton(action: AskIntent()) { Label("問う", systemImage: "mic") }
        }
        .displayName("問う")
        .description("読書シートを開いて、声で問います")
    }
}
