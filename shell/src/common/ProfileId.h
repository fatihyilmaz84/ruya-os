#pragma once

#include <QRegularExpression>
#include <QString>

// The form of a ruya-profiles profile id as every service checks it ([A-Za-z0-9_-], 1 to 32
// bytes): the one copy the shell's mock backends use to answer as their service does.
inline bool validProfileId(const QString &id)
{
    static const QRegularExpression form(QRegularExpression::anchoredPattern(QStringLiteral("[A-Za-z0-9_-]{1,32}")));
    return form.match(id).hasMatch();
}
