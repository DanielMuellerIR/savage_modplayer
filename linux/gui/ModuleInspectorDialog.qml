import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Dialog {
    id: dialog

    required property color accent
    required property color backdrop
    required property color primary
    required property color secondary
    required property var send
    required property real fontScale
    required property var inspection
    required property var instrumentDetails

    anchors.centerIn: parent
    font.pixelSize: 13
    modal: true
    standardButtons: Dialog.Close
    title: qsTr("Modul-Inspektor")

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        Label {
            Layout.fillWidth: true
            elide: Text.ElideMiddle
            text: inspection.title || ""

            font {
                bold: true
                pixelSize: 20 * dialog.fontScale
            }
        }
        TabBar {
            id: inspectorTabs

            Layout.fillWidth: true

            TabButton {
                text: qsTr("Übersicht")
            }
            TabButton {
                text: qsTr("Instrumente")
            }
            TabButton {
                text: qsTr("Effekte")
            }
        }
        StackLayout {
            Layout.fillHeight: true
            Layout.fillWidth: true
            currentIndex: inspectorTabs.currentIndex

            ScrollView {
                id: overviewScroll

                clip: true
                contentWidth: availableWidth

                ColumnLayout {
                    spacing: 8
                    width: overviewScroll.availableWidth

                    Repeater {
                        model: [["Format", inspection.format || ""], [qsTr("Songpositionen / Patterns"), (inspection.orders || []).length + " / " + (inspection.patternCount || 0)], [qsTr("Kanalplätze / benutzt"), (inspection.channels || 0) + " / " + (inspection.usedChannels || 0)], [qsTr("Instrumente / Samples"), (inspection.instrumentCount || 0) + " / " + (inspection.sampleCount || 0)], [qsTr("Starttempo / Ticks pro Zeile"), (inspection.initialTempo || 0) + " BPM / " + (inspection.initialSpeed || 0)], [qsTr("Startlautstärke"), (inspection.initialVolume || 0) + "/" + (inspection.volumeScale || 64)], [qsTr("Frequenzmodell"), inspection.linearFrequency ? "Linear" : "Amiga"]]

                        RowLayout {
                            required property var modelData

                            Layout.fillWidth: true

                            Label {
                                Layout.preferredWidth: 220
                                color: secondary
                                text: modelData[0]
                            }
                            Label {
                                Layout.fillWidth: true
                                text: modelData[1]
                            }
                        }
                    }
                    GroupBox {
                        Layout.fillWidth: true
                        title: qsTr("Herkunft")

                        ColumnLayout {
                            spacing: 8
                            width: parent.width

                            Label {
                                Layout.fillWidth: true
                                color: secondary
                                text: inspection.tracker ? "Tracker: " + inspection.tracker : qsTr("Trackerherkunft ist im geladenen Modell nicht enthalten.")
                                wrapMode: Text.Wrap
                            }
                            Label {
                                color: secondary
                                text: inspection.artist ? qsTr("Künstlerfeld: ") + inspection.artist : qsTr("Kein explizites Künstlerfeld vorhanden.")
                            }
                            Repeater {
                                model: Object.keys(inspection.origin || {})

                                RowLayout {
                                    required property var modelData

                                    Layout.fillWidth: true

                                    Label {
                                        text: ({
                                            "Erstellerversion (cwtv)": qsTr("Erstellerversion (cwtv)"),
                                            "Benötigte IT-Version (cmwt)": qsTr("Benötigte IT-Version (cmwt)"),
                                            "IT-Modus": qsTr("IT-Modus"),
                                            "Zuletzt mit OpenMPT gespeichert": qsTr("Zuletzt mit OpenMPT gespeichert")
                                        })[modelData] || modelData
                                    }
                                    Item {
                                        Layout.fillWidth: true
                                    }
                                    Label {
                                        text: inspection.origin[modelData] === "Instrumente"
                                            ? qsTr("Instrumente") : inspection.origin[modelData]
                                    }
                                }
                            }
                            Label {
                                Layout.fillWidth: true
                                color: secondary
                                font.pixelSize: 11 * dialog.fontScale
                                text: qsTr("Namen und Textzeilen werden nicht als Künstlerangaben interpretiert.")
                                wrapMode: Text.Wrap
                            }
                        }
                    }
                    Label {
                        font.bold: true
                        text: qsTr("Songpositionen und Pattern-Aufbau")
                    }
                    Repeater {
                        model: inspection.orders || []

                        RowLayout {
                            required property var modelData

                            Layout.fillWidth: true

                            Label {
                                Layout.fillWidth: true
                                text: "Position " + modelData.position + " · Pattern " + modelData.pattern + " · " + modelData.rows + qsTr(" Zeilen")
                            }
                            FormButton {
                                text: qsTr("Springen")

                                onClicked: send("seek", {
                                    index: modelData.position
                                })
                            }
                        }
                    }
                    Repeater {
                        model: inspection.patternRows || []

                        RowLayout {
                            required property var modelData

                            Layout.fillWidth: true

                            Label {
                                text: "Pattern " + modelData.index
                            }
                            Item {
                                Layout.fillWidth: true
                            }
                            Label {
                                text: modelData.rows + qsTr(" Zeilen · ") + modelData.uses + qsTr("× in der Liste")
                            }
                        }
                    }
                    Label {
                        font.bold: true
                        text: qsTr("Kompatibilität")
                    }
                    Label {
                        color: secondary
                        text: !(inspection.warnings || []).length ? qsTr("Keine erfassten Kompatibilitätswarnungen.") : ""
                        visible: !!text
                    }
                    Repeater {
                        model: inspection.findings || []

                        ColumnLayout {
                            required property var modelData

                            Layout.fillWidth: true

                            Label {
                                Layout.fillWidth: true
                                font.bold: true
                                text: modelData.identifier + " · " + ({
                                        supported: qsTr("Unterstützt"),
                                        irrelevantForPCM: qsTr("Keine PCM-Wirkung"),
                                        metadataOnly: qsTr("Nur Metadaten"),
                                        midiOrPluginOnly: qsTr("Externer MIDI-/Pluginpfad"),
                                        unsupported: qsTr("Nicht unterstützt"),
                                        differentPlayback: qsTr("Abweichende Wiedergabe")
                                    })[modelData.support]
                                wrapMode: Text.Wrap
                            }
                            Label {
                                color: secondary
                                text: modelData.used ? qsTr("Verwendet") : qsTr("Gespeichert, nicht verwendet")
                            }
                            Label {
                                Layout.fillWidth: true
                                text: modelData.detail
                                wrapMode: Text.Wrap
                            }
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        color: "#cf922b"
                        text: (inspection.warnings || []).join("\n")
                        wrapMode: Text.Wrap
                    }
                }
            }
            ScrollView {
                id: instrumentScroll

                clip: true
                contentWidth: availableWidth

                ColumnLayout {
                    spacing: 20
                    width: instrumentScroll.availableWidth

                    Label {
                        color: secondary
                        text: "Instrument"
                    }
                    FormCombo {
                        Layout.fillWidth: true
                        displayText: currentIndex >= 0 && model[currentIndex] ? model[currentIndex].index + " · " + model[currentIndex].name : qsTr("Keine Instrumentplätze vorhanden.")
                        model: inspection.instruments || []
                        textRole: "name"

                        onActivated: send("instrument", {
                            index: model[currentIndex].index
                        })
                    }
                    InstrumentDetails {
                        Layout.fillWidth: true
                        accent: dialog.accent
                        backdrop: dialog.backdrop
                        details: instrumentDetails
                        primary: dialog.primary
                        secondary: dialog.secondary
                        textScale: 1
                    }
                }
            }
            ListView {
                clip: true
                model: inspection.effects || []

                delegate: ColumnLayout {
                    required property var modelData

                    spacing: 4
                    width: ListView.view.width

                    Label {
                        font.bold: true
                        text: modelData.code + " · " + modelData.name + " · " + modelData.count + "×"
                    }
                    Label {
                        color: secondary
                        text: modelData.volumeColumn ? qsTr("Volume-Spalte") : qsTr("Effektspalte")
                    }
                    Label {
                        Layout.fillWidth: true
                        color: secondary
                        text: modelData.detail
                        wrapMode: Text.Wrap
                    }
                    Label {
                        color: "#e7a04b"
                        text: qsTr("Derzeit ignoriert")
                        visible: !modelData.implemented
                    }
                    Label {
                        Layout.fillWidth: true
                        font.family: desktopMonoFontFamily
                        text: qsTr("Übernommene Parameter: ") + (modelData.parameters || []).slice(0, 32).map(v => modelData.volumeColumn && inspection.formatCode !== "xm" ? v : v.toString(16).toUpperCase().padStart(2, "0")).join(" ")
                        wrapMode: Text.Wrap
                    }
                    Item {
                        height: 10
                    }
                }
            }
        }
    }
}
