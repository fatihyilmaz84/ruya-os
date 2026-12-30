#pragma once

#include <QStringList>

// The looks (avatar or colour ids) nobody on this console has, in the catalogue's order; all of them once every one is
// taken. A new profile gets one of these (04 section 5.19).
namespace ruya {
inline QStringList freeLooks(const QStringList &all, const QStringList &used)
{
    QStringList free;
    for (const QString &id : all) {
        if (!used.contains(id))
            free.append(id);
    }
    return free.isEmpty() ? all : free;
}
} // namespace ruya
