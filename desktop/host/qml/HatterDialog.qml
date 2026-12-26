import QtQuick
import QtQuick.Controls.Material

// A question with up to three buttons, as Android's AlertDialog: the first
// on the right, the third on the left. It answers with the button's index.
HatterPopup {
    id: dialog
    property string message
    property string button1
    property string button2
    property string button3

    anchors.centerIn: parent
    width: Math.min(parent.width - 48, 400)

    component Choice: Button {
        id: choice
        required property int index
        flat: true
        visible: text !== ""
        onClicked: dialog.choose(index)
        NoRipple { control: choice }
    }

    Label {
        objectName: "message"
        width: parent.width
        textFormat: Text.PlainText
        text: dialog.message
        wrapMode: Text.Wrap
        visible: text !== ""
    }

    footer: Item {
        implicitHeight: buttons.implicitHeight + 16
        Choice {
            index: 2
            text: dialog.button3
            anchors.left: parent.left
            anchors.leftMargin: 8
            anchors.verticalCenter: parent.verticalCenter
        }
        Row {
            id: buttons
            anchors.right: parent.right
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8
            Choice { index: 1; text: dialog.button2 }
            Choice { index: 0; text: dialog.button1 }
        }
    }
}
