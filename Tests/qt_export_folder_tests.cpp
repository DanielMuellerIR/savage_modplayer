#include "WAVExportFolder.h"

#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <iostream>

int main(int argc, char **argv)
{
    if (argc != 2) return 2;
    QFile fixture(QString::fromLocal8Bit(argv[1]));
    if (!fixture.open(QIODevice::ReadOnly)) return 2;
    const auto cases = QJsonDocument::fromJson(fixture.readAll()).object();
    for (const bool expected : {true, false}) {
        const auto names = cases.value(expected ? "valid" : "invalid").toArray();
        if (names.isEmpty()) return 2;
        for (const auto name : names) {
            if (validWAVExportFolderName(name.toString()) != expected) {
                std::cerr << "Unerwartetes Ergebnis für " << name.toString().toStdString() << '\n';
                return 1;
            }
        }
    }
    return 0;
}
