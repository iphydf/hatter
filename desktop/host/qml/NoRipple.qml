import QtQuick
import QtQuick.Templates as T

// Hide the Material ripple of a control without GL. The software renderer
// draws it unclipped at the top of the window.
Binding {
    required property T.AbstractButton control

    // Look in the background, and in the indicator for a switch.
    target: {
        for (const part of control ? [control.background, control.indicator] : []) {
            for (let i = 0; part && i < part.children.length; ++i) {
                if (String(part.children[i]).startsWith("QQuickMaterialRipple")) {
                    return part.children[i]
                }
            }
        }
        return null
    }
    property: "visible"
    value: false
    when: control !== null && control.GraphicsInfo.api === GraphicsInfo.Software
}
