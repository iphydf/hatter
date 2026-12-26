import QtQuick

// Without its shadow where the window is drawn without GL, which can't
// draw it: else its background shows elsewhere, or not at all.
Binding {
    required property Item background

    target: background
    property: "layer.enabled"
    value: false
    when: background !== null && background.GraphicsInfo.api === GraphicsInfo.Software
}
