#pragma once

#include <QRegularExpression>
#include <QString>

// Flatpak's app-id grammar as ruya-flatpak's valid_app_id has it: three dot-separated parts or more, each of ASCII
// letters, digits, '_' and '-' and not starting with a digit, no '-' in front, at most 255 bytes. The one copy the
// shell's mock backends use to answer as their service does.
inline bool validAppId(const QString &id)
{
    static const QRegularExpression form(QRegularExpression::anchoredPattern(
        QStringLiteral("(?!-)[A-Za-z_-][A-Za-z0-9_-]*(\\.[A-Za-z_-][A-Za-z0-9_-]*){2,}")));
    return id.size() <= 255 && form.match(id).hasMatch();
}
