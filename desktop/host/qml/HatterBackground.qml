import QtQuick

Rectangle {
    // Colours the app chose, or undefined.
    property var ownBackground
    property var ownBorder
    color: ownBackground ?? "transparent"
    border { width: ownBorder ? 1 : 0; color: ownBorder ?? "transparent" }
    z: -1
}
