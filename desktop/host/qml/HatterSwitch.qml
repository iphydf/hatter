import QtQuick
import QtQuick.Controls.Material

// Shows the state set by the app. Flips are reported but not applied.
Switch {
    id: toggle
    // Remove default spacing. Apps add their own.
    padding: 0
    spacing: 0
    NoRipple { control: toggle }
}
