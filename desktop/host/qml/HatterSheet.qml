import QtQuick
import QtQuick.Controls.Material

// A list of choices from the bottom of the window, as Android's bottom
// sheet. It answers with the choice's index. The list scrolls if it doesn't
// fit into the window.
HatterPopup {
    id: sheet
    property var items: []

    x: (parent.width - width) / 2
    y: parent.height - height
    width: Math.min(parent.width, 560)
    height: Math.min(implicitHeight, parent.height)
    padding: 0
    topPadding: 8
    bottomPadding: 8

    contentItem: ScrollView {
        contentWidth: availableWidth

        Column {
            width: parent.width
            Repeater {
                model: sheet.items
                ItemDelegate {
                    id: item
                    objectName: "item"
                    width: parent.width
                    text: modelData
                    // Its text as it is, never as markup, in Material's colours.
                    contentItem: Text {
                        text: item.text
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font: item.font
                        verticalAlignment: Text.AlignVCenter
                        color: item.enabled ? item.Material.foreground : item.Material.hintTextColor
                    }
                    onClicked: sheet.choose(index)
                    NoRipple { control: item }
                }
            }
        }
    }
}
