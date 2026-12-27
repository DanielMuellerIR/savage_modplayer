import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Dialog {
    id: dialog

    required property color secondary
    required property var send
    required property real fontScale
    required property var session
    required property var fileDialogs
    required property var moduleInfo

    readonly property string folderName: exportFolder.text.trim()
    readonly property bool validFolder: folderName.length > 0 && folderName.length <= 255
        && !/[\\\/\x00-\x1f:*?"<>|]/.test(folderName) && !folderName.endsWith(".")
        && !/^(con|prn|aux|nul|conin\$|conout\$|com[0-9¹²³]|lpt[0-9¹²³]) *(\.|$)/i.test(folderName)

    anchors.centerIn: parent
    font.pixelSize: 11 * dialog.fontScale
    modal: true
    title: qsTr("OFFLINE-WAV-EXPORT")

    onOpened: {
        session.exportProgress = 0;
        session.exportResult = "";
        send("prepareExport");
        exportFolder.text = (moduleInfo.title || qsTr("Modul")).replace(/[\\\/\x00-\x1f:*?"<>|]/g, "_") + qsTr("-Kanalspuren");
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 16

        Label {
            Layout.fillWidth: true
            text: session.exportTitle
            wrapMode: Text.Wrap
        }
        TabBar {
            id: exportKind

            Layout.fillWidth: true

            TabButton {
                text: qsTr("Stereo-Mix")
            }
            TabButton {
                text: qsTr("Kanalspuren")
            }
        }
        Label {
            Layout.fillWidth: true
            text: exportKind.currentIndex ? qsTr("Eine Stereo-Float32-WAV je logischem Kanal, dazu Referenzmix und Begleitdatei. Alle Dateien beginnen gemeinsam und verwenden denselben Pegelfaktor.") : qsTr("Exportiert den gesamten Titel offline in eine Stereo-WAV-Datei.")
            wrapMode: Text.Wrap
        }
        ColumnLayout {
            Layout.fillWidth: true
            visible: exportKind.currentIndex === 1

            Label {
                text: qsTr("Neuer Ordnername")
            }
            TextField {
                id: exportFolder

                Layout.fillWidth: true
                placeholderText: qsTr("Kanalspuren")
            }
        }
        Label {
            Layout.fillWidth: true
            color: secondary
            text: qsTr("Übernimmt Mute/Solo, Clock, Interpolation und Separation. Limiter, Mixerlautstärke und externer LED-Ausgabefilter sind nicht enthalten.")
            visible: exportKind.currentIndex === 1
            wrapMode: Text.Wrap
        }
        RowLayout {
            Label {
                text: qsTr("Dauer begrenzen:")
            }
            FormCombo {
                id: exportSeconds

                Layout.fillWidth: true
                currentIndex: 1
                displayText: qsTr("%1 Min.").arg(currentValue / 60)
                model: [60, 180, 300, 600]
            }
        }
        ProgressBar {
            Layout.fillWidth: true
            value: session.exportProgress
            visible: session.exporting || session.exportProgress > 0
        }
        Label {
            Layout.fillWidth: true
            text: session.exportResult ? qsTr("Erfolgreich gesichert!") : ""
            visible: !!session.exportResult
            wrapMode: Text.Wrap
        }
        RowLayout {
            FormButton {
                text: session.exporting ? qsTr("Abbrechen") : qsTr("Schließen")

                onClicked: {
                    if (session.exporting)
                        send("exportCancel");
                    else
                        dialog.close();
                }
            }
            Item {
                Layout.fillWidth: true
            }
            FormButton {
                text: qsTr("Ordner zeigen")
                visible: !!session.exportResult

                onClicked: fileDialogs.reveal(session.exportResult)
            }
            FormButton {
                enabled: !session.exporting && (exportKind.currentIndex === 0 || dialog.validFolder)
                text: qsTr("Ziel wählen …")

                onClicked: {
                    let path = exportKind.currentIndex === 0 ? fileDialogs.saveFile(qsTr("Song als WAV exportieren"), session.exportTitle.replace(/[\\\/\x00-\x1f:*?"<>|]/g, "_") + ".wav", "WAV (*.wav)", true) : fileDialogs.chooseFolder(qsTr("Zielverzeichnis für Kanalspuren"));
                    if (path) {
                        session.exporting = true;
                        send("export", {
                            path: path,
                            folderName: dialog.folderName,
                            kind: exportKind.currentIndex ? "stems" : "mix",
                            overwrite: exportKind.currentIndex === 0 && fileDialogs.overwriteApproved(path),
                            seconds: exportSeconds.currentValue
                        });
                    }
                }
            }
        }
    }
}
