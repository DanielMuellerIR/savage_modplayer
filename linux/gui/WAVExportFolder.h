#pragma once

#include <QRegularExpression>
#include <QString>

inline bool validWAVExportFolderName(const QString &name)
{
    // Dieselben Zeichenklassen wie CharacterSet.controlCharacters in Swift.
    static const QRegularExpression invalid(R"([\\/\p{Cc}\p{Cf}:*?"<>|])");
    static const QRegularExpression reserved(
        R"(^(con|prn|aux|nul|conin\$|conout\$|com[0-9¹²³]|lpt[0-9¹²³]) *(?:\.|$))",
        QRegularExpression::CaseInsensitiveOption);
    return !name.isEmpty() && name.size() <= 255 && name == name.trimmed() && !name.endsWith('.')
        && !invalid.match(name).hasMatch() && !reserved.match(name).hasMatch();
}
