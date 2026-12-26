import QtQuick
import QtQuick.Controls.Material

// The control of a HatterField for several lines. The text scrolls if it has
// more than maxLines lines or doesn't fit into the field.
Item {
    id: area

    required property Item field

    implicitWidth: Math.max(lines.implicitBackgroundWidth, unwrapped.implicitWidth + lines.leftPadding
                                                           + lines.rightPadding)
    implicitHeight: Math.max(lines.implicitBackgroundHeight, Math.min(lines.lineCount, field.maxLines)
                                                             * lines.contentHeight / lines.lineCount
                                                             + lines.topPadding - lines.topInset + lines.bottomPadding)

    // The control wraps the text. We measure how wide it would be otherwise.
    Text {
        id: unwrapped
        visible: false
        text: area.field.label + "\n" + lines.text
        textFormat: Text.PlainText
        font: lines.font
    }

    FontMetrics {
        id: metrics
        font: lines.font
    }

    Flickable {
        anchors.fill: parent
        // Half of the label is above the border. We don't want to clip it.
        anchors.topMargin: -lines.topInset
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        TextArea.flickable: TextArea {
            id: lines

            focus: true
            text: area.field.text
            onTextChanged: area.field.edited(lines)
            placeholderText: area.field.label
            horizontalAlignment: area.field.horizontalAlignment
            wrapMode: TextEdit.Wrap
            topInset: area.field.label === "" ? 0 : metrics.height / 2
            Accessible.name: area.field.Accessible.name
            // Tab should move the focus instead of inserting a tab character.
            Keys.onTabPressed: nextItemInFocusChain().forceActiveFocus(Qt.TabFocusReason)
            Keys.onBacktabPressed: nextItemInFocusChain(false).forceActiveFocus(Qt.BacktabFocusReason)

            FieldParts { field: area.field; input: lines }
        }
    }
}
