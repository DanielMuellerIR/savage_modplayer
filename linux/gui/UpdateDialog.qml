import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Dialog {
    id: dialog

    required property color secondary
    required property real fontScale
    required property var updates
    property bool restartAvailable: false
    property bool writing: false
    property bool playing: false
    objectName: "updateDialog"
    anchors.centerIn: parent
    modal: true
    title: qsTr("Softwareupdate")
    font.pixelSize: 13 * dialog.fontScale
    closePolicy: updates.busy ? Popup.NoAutoClose : Popup.CloseOnEscape
    ScrollView {
        id: updateScroll
        anchors.fill: parent
        implicitHeight: updateContent.implicitHeight
        contentWidth: availableWidth
        clip: true
        ColumnLayout {
            id: updateContent
            width: updateScroll.availableWidth
            spacing: 14
            Label {
                Layout.fillWidth: true
                text: updates.status
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
            }
            ProgressBar {
                Layout.fillWidth: true
                visible: updates.busy
                value: updates.progress
                indeterminate: updates.progress <= 0
            }
            Label {
                Layout.fillWidth: true
                visible: !!updates.notes
                text: updates.notes
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
            }
            Label {
                Layout.fillWidth: true
                text: qsTr("Updateprüfung: GitHub Pages · Download nach Bestätigung: GitHub Releases. Signatur, Größe und SHA-256 werden geprüft.")
                color: secondary
                font.pixelSize: 11 * dialog.fontScale
                wrapMode: Text.Wrap
            }
        }
    }
    Dialog {
        id: restartConfirmation
        anchors.centerIn: parent
        modal: true
        width: Math.min(380, dialog.width - 24)
        title: qsTr("Jetzt neu starten?")
        standardButtons: Dialog.Yes | Dialog.No
        Label {
            width: parent.width
            wrapMode: Text.Wrap
            text: dialog.playing ? qsTr("Der Neustart beendet die Wiedergabe. Fortfahren?")
                                 : qsTr("Die neue Version von Savage Mod Player starten?")
        }
        onAccepted: if (!dialog.writing && !updates.busy && updates.installed) updates.restart()
    }
    footer: DialogButtonBox {
        FormButton {
            objectName: "restartUpdateButton"
            text: qsTr("Jetzt neu starten")
            visible: dialog.restartAvailable && updates.installed
            enabled: !dialog.writing && !updates.busy
            ToolTip.visible: hovered
            ToolTip.text: dialog.writing ? qsTr("Warte, bis der Export abgeschlossen ist.")
                                         : qsTr("Die installierte Version öffnen")
            onClicked: restartConfirmation.open()
        }
        FormButton {
            objectName: "cancelUpdateButton"
            text: updates.busy ? qsTr("Abbrechen") : (dialog.restartAvailable && updates.installed
                  ? qsTr("Beim nächsten Start") : qsTr("Schließen"))
            onClicked: updates.busy ? updates.cancel() : dialog.close()
        }
        FormButton {
            objectName: "installUpdateButton"
            text: qsTr("Update installieren")
            visible: !!updates.offeredVersion && !updates.installed
            enabled: updates.canInstall && !updates.busy
            onClicked: updates.install()
        }
    }
}
