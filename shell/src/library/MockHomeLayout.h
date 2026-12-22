#pragma once

#include "LibraryBackend.h"

#include <QHash>

// One profile's Home in the mock Library, by the rules of ruya-library's home.rs (RUY-1879): a pin and a hidden
// item are kept under the installation id the caller named and served as their game's id, once per game; an
// entry whose installation is gone goes on under the installation its linked game still has, else it is dropped by
// the next change. Each change answers a Library1 status string. api/cases/library-home.json holds the cases the
// service and this are both tested with.
class MockHomeLayout
{
public:
    // The game an installation id belongs to.
    struct Holder
    {
        QString game;           // its id
        QString preferred;      // the installation Play uses
        bool listed = false;    // the installation itself is in the list (else only its link names it)
    };
    using Holders = QHash<QString, Holder>; // installation id -> its game

    LibraryHome home(const Holders &holders) const;
    void settle(const Holders &holders);
    void setRows(const QList<LibraryHomeRow> &rows) { m_rows = rows; }

    QString setRowHidden(const QString &row, bool hidden);
    QString moveRow(const QString &row, uint index);
    QString pin(const QString &item, const Holders &holders) { return add(m_pinned, item, holders); }
    QString unpin(const QString &item, const Holders &holders);
    QString movePin(const QString &item, uint index, const Holders &holders);
    QString setItemHidden(const QString &item, bool hidden, const Holders &holders);

private:
    static QString add(QStringList &list, const QString &item, const Holders &holders);
    // The place of row, or -1 with its status in *status ("unknown" or "invalid").
    int rowAt(const QString &row, QString *status) const;

    QList<LibraryHomeRow> m_rows = LibraryHome::defaults().rows;
    QStringList m_pinned;
    QStringList m_hidden;
};
