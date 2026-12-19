import QtQuick
import QtQuick.Controls.Material

// A count as Material's badge: a pill in the accent, or a quieter grey, at
// least as wide as it is tall.
Control {
    id: badge
    property int count
    property bool quiet
    // Shown as it is, like the app's other text.
    property alias text: label.text
    // Material draws a single character in a circle, and pads longer text.
    leftPadding: label.text.length > 1 ? 4 : 0
    rightPadding: leftPadding
    topPadding: 0
    bottomPadding: 0
    contentItem: Text {
        id: label
        text: badge.count > 999 ? (999).toLocaleString(Qt.locale(), "f", 0) + "+"
                                : badge.count.toLocaleString(Qt.locale(), "f", 0)
        textFormat: Text.PlainText
        font.pixelSize: 11
        font.weight: Font.Medium
        color: badge.quiet ? badge.Material.background : badge.Material.primaryHighlightedTextColor
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }
    background: Rectangle {
        implicitWidth: 16
        implicitHeight: 16
        radius: height / 2
        color: badge.quiet ? badge.Material.hintTextColor : badge.Material.accentColor
    }
}
