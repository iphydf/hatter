import QtQuick
import QtQuick.Controls.Material

// Draw the hint and the border of a HatterField in its control. Empty fields
// show the label inside. Otherwise, the label is in the border. We only show
// the hint while the field is empty.
Text {
    id: parts
    objectName: "hint"

    required property Item field
    required property Item input
    readonly property real corner: field.corner

    x: input.leftPadding
    y: input.topPadding
    width: input.width - input.leftPadding - input.rightPadding
    height: input.height - input.topPadding - input.bottomPadding
    verticalAlignment: input.verticalAlignment
    visible: input.length === 0 && input.preeditText === "" && (field.label === "" || input.activeFocus)
    text: field.hint
    textFormat: Text.PlainText
    font: input.font
    color: input.Material.hintTextColor
    elide: Text.ElideRight

    onCornerChanged: if (corner > 0) input.background = rounded.createObject(input)

    Component {
        id: rounded

        Rectangle {
            implicitHeight: 56
            color: "transparent"
            radius: Math.min(parts.corner, height / 2)
            border.width: parts.input.activeFocus ? 2 : 1
            border.color: parts.input.activeFocus ? parts.input.Material.accentColor
                                                  : parts.input.Material.hintTextColor
        }
    }
}
