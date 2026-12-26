import QtQuick
import QtQuick.Controls.Material

Flickable {
    property bool vertical: true
    flickableDirection: vertical ? Flickable.VerticalFlick : Flickable.HorizontalFlick
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    ScrollBar.vertical: ScrollBar {}
    ScrollBar.horizontal: ScrollBar {}
}
