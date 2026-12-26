import QtQuick
import QtQuick.Controls.Material
import QtQuick.Templates as T

// A text field. Qt has one control for a single line and another one for
// several lines. We create it when the app sets the input type.
T.Pane {
    id: root

    property string text
    property string label
    property string hint
    // Radius of the border. If it's 0, Material's own border stays.
    property real corner
    property int maxLines: 0x7fffffff
    property int horizontalAlignment: Text.AlignLeft
    // This is undefined if the app sets no colour.
    property var ownColour
    // The host sets these from UI_PROP_INPUT_TYPE.
    property bool password
    property bool number
    property bool address
    property var multiline

    // Show the start of a new text unless the user is typing.
    function edited(input) {
        if (!input.activeFocus) {
            input.cursorPosition = 0
        }
        text = input.text
    }

    implicitWidth: implicitContentWidth
    implicitHeight: implicitContentHeight
    Material.foreground: ownColour
    // Screen readers should only find the control. We pass our name on to it.
    Accessible.ignored: true

    contentItem: Loader {
        focus: true
        sourceComponent: root.multiline === undefined ? null : root.multiline ? several : single
    }

    Component {
        id: single

        TextField {
            id: line
            focus: true
            text: root.text
            onTextChanged: root.edited(line)
            placeholderText: root.label
            horizontalAlignment: root.horizontalAlignment
            echoMode: root.password ? TextInput.Password : TextInput.Normal
            inputMethodHints: root.number ? Qt.ImhFormattedNumbersOnly
                                          : root.address ? Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText : Qt.ImhNone
            Accessible.name: root.Accessible.name

            FieldParts { field: root; input: line }
        }
    }

    Component {
        id: several

        HatterArea { field: root }
    }
}
