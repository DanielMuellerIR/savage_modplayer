import QtQuick
import QtQuick.Controls as Controls

Controls.Button {
    Controls.ToolTip.delay: 700
    Controls.ToolTip.text: text
    Controls.ToolTip.visible: hovered && text.length > 0
    horizontalPadding: 10
    implicitHeight: Math.max(28, contentItem.implicitHeight + 10)
    verticalPadding: 4
}
