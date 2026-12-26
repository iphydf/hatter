import QtQuick
import QtQuick.Controls.Material

// A lazy column: items only for the rows that show, which the host's Rows
// has the app fill, as Android's RecyclerView.
ListView {
    id: list
    property QtObject rows
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    reuseItems: true
    // We don't use a current item. Qt would keep its row even if it's not
    // visible.
    currentIndex: -1
    ScrollBar.vertical: ScrollBar {}

    function center(index) {
        positionViewAtIndex(index, ListView.Center)
    }

    // Scroll until the item is gap pixels below the top again. We don't set
    // contentY if the item hasn't moved because that would stop a flick.
    function hold(index, gap) {
        if (!itemAtIndex(index)) {
            positionViewAtIndex(index, ListView.Contain)
        }
        const y = itemAtIndex(index).y - gap
        if (y !== contentY) {
            contentY = Math.max(originY - topMargin, Math.min(y, originY + contentHeight - height))
        }
    }

    delegate: Item {
        id: row
        required property int index
        width: ListView.view.width
        Component.onCompleted: list.rows.bind(row, index)
        ListView.onReused: list.rows.bind(row, index)
        ListView.onPooled: list.rows.pool(row)
        // Not when the list itself goes, with its Rows.
        Component.onDestruction: if (list.rows) list.rows.release(row)
    }
}
