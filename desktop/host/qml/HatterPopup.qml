import QtQuick
import QtQuick.Controls.Material

// The common part of dialogs and sheets. The host sets `answer` to the value
// for a dismissed popup.
Dialog {
    id: popup

    property int answer
    signal answered(int action)

    function choose(action) {
        answer = action
        close()
    }

    NoShadow { background: popup.background }

    modal: true
    // Android's scrim, dark in both themes.
    Overlay.modal: Rectangle {
        color: Qt.rgba(0, 0, 0, 0.32)
    }
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    // The title as it is, never as markup, in Material's own header.
    Component.onCompleted: header.textFormat = Text.PlainText

    onClosed: answered(answer)
}
