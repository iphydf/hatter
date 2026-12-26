import QtQuick
import QtQuick.Controls.Material

// The app's text as it is, as on Android, never as markup: it may be a
// peer's.
Text {
    textFormat: Text.PlainText
    wrapMode: Text.Wrap
    property int maxLines: 0x7fffffff
    maximumLineCount: maxLines
    elide: maxLines < 0x7fffffff ? Text.ElideRight : Text.ElideNone
    // The app's colour, or undefined.
    property var ownColour
    color: ownColour !== undefined ? ownColour : Material.foreground
    font.pixelSize: 14
}
