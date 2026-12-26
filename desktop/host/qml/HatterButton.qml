import QtQuick
import QtQuick.Controls.Material

// Its text as it is, never as markup, in Material's colours for a button.
Button {
    id: button
    // The host sets these and `highlighted` from UI_PROP_EMPHASIS.
    property bool tonal: true
    property bool destructive: false
    // Colours the app chose, or undefined.
    property var ownBackground
    property var ownColour
    readonly property var pane: ApplicationWindow.window
    property int maxLines: 0x7fffffff

    flat: !highlighted && !tonal
    Material.background: ownBackground !== undefined ? ownBackground
        : tonal && enabled && pane ? pane.softAccent : undefined

    Rectangle {
        anchors.fill: button.background
        visible: button.destructive
        color: "transparent"
        radius: height / 2
        border.color: button.Material.hintTextColor
    }

    NoShadow { background: button.background }
    NoRipple { control: button }

    contentItem: Text {
        text: button.text
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        maximumLineCount: button.maxLines
        elide: Text.ElideRight
        font: button.font
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        color: !button.enabled ? button.Material.hintTextColor
            : button.ownColour !== undefined ? button.ownColour
            : button.destructive && button.pane ? button.pane.errorColor
            : button.flat ? button.Material.accentColor
            : button.highlighted ? button.Material.primaryHighlightedTextColor : button.Material.foreground
    }
}
